// Package node: an embedded Tailscale node (tsnet) with a small local control API.
// See "Network helper" in ../../CONTRACT.md.
package node

import (
	"bytes"
	"context"
	"crypto/subtle"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/http"
	"net/http/httputil"
	"net/netip"
	"net/url"
	"os"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"

	"tailscale.com/client/local"
	"tailscale.com/client/tailscale/apitype"
	"tailscale.com/tailcfg"
	"tailscale.com/tsnet"
)

// Same ports on both ends: Moonlight takes them from what the host announces.
var (
	tcpPorts   = []int{57984, 57989, 57990, 58010}
	udpPorts   = []int{57998, 57999, 58000, 58002}
	agentPort  = 57980
	webPort    = 57990 // the streaming server's settings page: owner only
	streamPort = 57989
)

type (
	dialFunc  func(ctx context.Context, network, addr string) (net.Conn, error)
	allowFunc func(remote net.Addr) bool
	// eventFunc reports kind "denied" or "dial_failed" (err nil for denied); may be nil.
	eventFunc func(kind string, remote net.Addr, err error)
)

func (f eventFunc) emit(kind string, remote net.Addr, err error) {
	if f != nil {
		f(kind, remote, err)
	}
}

// ---- forwarding (plain net code, tested on loopback) ----

func forwardTCP(ln net.Listener, dial dialFunc, target string, allow allowFunc, onEvent eventFunc) {
	for {
		c, err := ln.Accept()
		if err != nil {
			return
		}
		if allow != nil && !allow(c.RemoteAddr()) {
			onEvent.emit("denied", c.RemoteAddr(), nil)
			c.Close()
			continue
		}
		go func() {
			ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
			up, err := dial(ctx, "tcp", target)
			cancel()
			if err != nil {
				onEvent.emit("dial_failed", c.RemoteAddr(), err)
				c.Close()
				return
			}
			done := make(chan struct{}, 2)
			pipe := func(dst, src net.Conn) { io.Copy(dst, src); done <- struct{}{} }
			go pipe(up, c)
			go pipe(c, up)
			<-done // either side closing ends the session
			c.Close()
			up.Close()
		}()
	}
}

// bigBuffers gives plain OS UDP sockets room for a video frame burst; Windows' defaults drop most of a keyframe. tsnet's gonet conns have no such setter and are skipped.
func bigBuffers(c any) {
	if s, ok := c.(interface {
		SetReadBuffer(int) error
		SetWriteBuffer(int) error
	}); ok {
		s.SetReadBuffer(4 << 20)
		s.SetWriteBuffer(4 << 20)
	}
}

// forwardUDP keeps one dialed socket per remote ip:port; replies go back to that remote.
// A session dies after `idle` without a reply. Returns when pc is closed.
func forwardUDP(pc net.PacketConn, dial dialFunc, target string, allow allowFunc, onEvent eventFunc, idle time.Duration) {
	bigBuffers(pc)
	var mu sync.Mutex
	sessions := map[string]net.Conn{}
	defer func() {
		mu.Lock()
		for _, c := range sessions {
			c.Close()
		}
		mu.Unlock()
	}()
	buf := make([]byte, 65535)
	for {
		n, remote, err := pc.ReadFrom(buf)
		if err != nil {
			return
		}
		if allow != nil && !allow(remote) {
			onEvent.emit("denied", remote, nil) // the ring dedups per ip/port
			continue
		}
		key := remote.String()
		mu.Lock()
		c := sessions[key]
		if c == nil {
			ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
			c, err = dial(ctx, "udp", target)
			cancel()
			if err != nil {
				mu.Unlock()
				onEvent.emit("dial_failed", remote, err)
				continue
			}
			bigBuffers(c)
			sessions[key] = c
			go func() {
				defer func() { mu.Lock(); delete(sessions, key); mu.Unlock(); c.Close() }()
				rb := make([]byte, 65535)
				for {
					c.SetReadDeadline(time.Now().Add(idle))
					m, err := c.Read(rb)
					if err != nil {
						return
					}
					pc.WriteTo(rb[:m], remote)
				}
			}()
		}
		mu.Unlock()
		c.Write(buf[:n])
	}
}

// ---- agent reverse proxy ----

// agentProxy forwards to target, replacing any caller-supplied X-Solinear-* headers. who gives the caller's
// login and device name ("" when unknown).
// keepAliveTransport keeps 8 idle connections per host: Go's default is 2, and the phone's pad sends 3 requests
// at once, so the rest would each open (and drop) a new connection.
func keepAliveTransport() *http.Transport {
	t := http.DefaultTransport.(*http.Transport).Clone()
	t.MaxIdleConnsPerHost = 8
	return t
}

func agentProxy(target *url.URL, secret string, who func(*http.Request) (string, string)) http.Handler {
	return &httputil.ReverseProxy{Transport: keepAliveTransport(), Rewrite: func(pr *httputil.ProxyRequest) {
		pr.SetURL(target)
		h := pr.Out.Header
		for k := range h {
			if strings.HasPrefix(http.CanonicalHeaderKey(k), "X-Solinear-") {
				delete(h, k)
			}
		}
		login, device := who(pr.In)
		h.Set("X-Solinear-Login", login)
		h.Set("X-Solinear-Device", device)
		h.Set("X-Solinear-Secret", secret)
	}}
}

// ---- control API ----

func requireToken(token string, next http.Handler) http.Handler {
	want := []byte("Bearer " + token)
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if subtle.ConstantTimeCompare([]byte(r.Header.Get("Authorization")), want) != 1 {
			writeJSON(w, 401, map[string]any{"error": "unauthorized"})
			return
		}
		next.ServeHTTP(w, r)
	})
}

func writeJSON(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	json.NewEncoder(w).Encode(v)
}

// group is a set of listeners that are closed together.
type group struct{ cs []io.Closer }

func (g *group) add(c io.Closer) { g.cs = append(g.cs, c) }
func (g *group) close() {
	for _, c := range g.cs {
		c.Close()
	}
	g.cs = nil
}

type whoisEntry struct {
	login, device string
	at            time.Time
	refreshing    bool
}

// Guest is a person on another Tailscale account the host owner let in. The host app decides what they may do;
// here they are only let through to the agent, and to the streaming ports while Admit is in the future.
type Guest struct {
	Login   string `json:"login"`
	Expires int64  `json:"expires"` // unix s; 0 = never
	Admit   int64  `json:"admit"`   // unix s: may reach the streaming ports until then; 0 = not now
}

// policy decides who may reach what on a host. Owner: everything. A listed guest: the agent, and the streaming
// ports (not the server's settings page) while admitted. Anyone else: only a try at the pairing code (allowCall).
type policy struct {
	mu     sync.Mutex
	owner  string
	guests []Guest
}

func (p *policy) set(owner string, g []Guest) {
	p.mu.Lock()
	p.owner, p.guests = owner, g
	p.mu.Unlock()
}

func (p *policy) setGuests(g []Guest) {
	p.mu.Lock()
	p.guests = g
	p.mu.Unlock()
}

func (p *policy) guestList() []Guest {
	p.mu.Lock()
	defer p.mu.Unlock()
	return append([]Guest(nil), p.guests...)
}

// isOwner: Tailscale gives every tagged device the one login "tagged-devices", which is nobody's account. On a tagged
// host it would be the owner's too, and let them all in.
func (p *policy) isOwner(login string) bool {
	p.mu.Lock()
	defer p.mu.Unlock()
	return login != "" && !strings.EqualFold(login, "tagged-devices") && strings.EqualFold(login, p.owner)
}

// guest is the live entry for login (listed, not expired), or nil.
func (p *policy) guest(login string, now time.Time) *Guest {
	p.mu.Lock()
	defer p.mu.Unlock()
	for i := range p.guests {
		g := p.guests[i]
		if login != "" && strings.EqualFold(g.Login, login) && (g.Expires == 0 || g.Expires > now.Unix()) {
			return &g
		}
	}
	return nil
}

func (p *policy) allowAgent(login string, now time.Time) bool {
	return p.isOwner(login) || p.guest(login, now) != nil
}

// allowCall is the agent's gate. Any other signed-in account that reaches this host (so the owner shared the machine
// with it) may try a pairing code, the host app checks it, and nothing else.
func (p *policy) allowCall(login, method, path string, now time.Time) bool {
	// the desktop wallpaper is the owner's alone: a guest is refused here already, before the agent's own check
	if strings.Contains(path, "/wallpaper") { // also any odd spelling of the path
		return p.isOwner(login)
	}
	if p.allowAgent(login, now) {
		return true
	}
	p.mu.Lock()
	defer p.mu.Unlock()
	return p.owner != "" && login != "" && method == http.MethodPost && path == "/pair-code"
}

func (p *policy) allowStream(login string, now time.Time) bool {
	if p.isOwner(login) {
		return true
	}
	g := p.guest(login, now)
	return g != nil && g.Admit > now.Unix()
}

type app struct {
	srv *tsnet.Server
	lc  *local.Client

	peersMu sync.Mutex
	peers   map[string]*http.Client // by peer IP, so dropping a dead peer's kept connections leaves the others' alone

	mu       sync.Mutex // guards host, client, web
	host     *group
	client   *group
	clientID int
	web      *group

	whoisMu    sync.Mutex
	whoisCache map[string]whoisEntry

	pol policy

	// service mode (standby.go): persist is the state dir ("" = a child of the app), hostOwner guarded by mu
	persist   string
	hostOwner string
	pmu       sync.Mutex // guards proxy, leases
	proxy     http.Handler
	leases    int

	evMu   sync.Mutex
	events []event
	evLast map[string]int64 // "ip|port|kind" -> last recorded, for the 30 s dedup

	whois func(ctx context.Context, ip string) (*apitype.WhoIsResponse, error) // nil: a.lc.WhoIs
}

// event is one failed connection attempt, shown in /status so a tester can tell why.
type event struct {
	At     int64  `json:"at"`
	Kind   string `json:"kind"` // denied | dial_failed | whois_failed
	Login  string `json:"login"`
	Device string `json:"device"`
	IP     string `json:"ip"`
	Port   int    `json:"port"`
	Error  string `json:"error"`
}

const maxEvents = 20

func (a *app) record(kind, login, device, ip string, port int, err error) {
	now := time.Now().Unix()
	key := ip + "|" + strconv.Itoa(port) + "|" + kind
	a.evMu.Lock()
	defer a.evMu.Unlock()
	if t, ok := a.evLast[key]; ok && now-t < 30 {
		return
	}
	if a.evLast == nil || len(a.evLast) > 200 {
		a.evLast = map[string]int64{}
	}
	a.evLast[key] = now
	e := event{now, kind, login, device, ip, port, ""}
	if err != nil {
		e.Error = err.Error()
	}
	a.events = append(a.events, e)
	if len(a.events) > maxEvents {
		a.events = a.events[len(a.events)-maxEvents:]
	}
}

func (a *app) eventList() []event {
	a.evMu.Lock()
	defer a.evMu.Unlock()
	return append([]event{}, a.events...)
}

func ipOf(remote string) string {
	if ap, err := netip.ParseAddrPort(remote); err == nil {
		return ap.Addr().String()
	}
	return remote
}

// hostEvents records host-side failures on tailnet port p; who comes from the whois cache only.
func (a *app) hostEvents(p int) eventFunc {
	return func(kind string, remote net.Addr, err error) {
		ip := ipOf(remote.String())
		a.whoisMu.Lock()
		e := a.whoisCache[ip]
		a.whoisMu.Unlock()
		a.record(kind, e.login, e.device, ip, p, err)
	}
}

// clientEvents records failures dialing the peer ip on port p.
func (a *app) clientEvents(ip string, p int) eventFunc {
	return func(kind string, _ net.Addr, err error) { a.record(kind, "", "", ip, p, err) }
}

// loginOf returns the tailnet login of a remote ("ip:port" or ip), "" if unknown. Cached 60s per IP.
func (a *app) loginOf(remote string) string {
	l, _ := a.whoOf(remote)
	return l
}

// whoOf is loginOf plus the caller's device name. A known caller past the 60 s is answered from the cache while a
// lookup runs beside it: the streaming loop asks for every packet, and waiting there would stall the stream.
func (a *app) whoOf(remote string) (string, string) {
	ip := ipOf(remote)
	a.whoisMu.Lock()
	e, ok := a.whoisCache[ip]
	age := time.Since(e.at)
	refresh := ok && age >= time.Minute && age < 5*time.Minute && !e.refreshing
	if refresh {
		e.refreshing = true
		a.whoisCache[ip] = e
	}
	a.whoisMu.Unlock()
	if refresh {
		go func() {
			a.lookup(ip)
			a.whoisMu.Lock()
			if e := a.whoisCache[ip]; e.refreshing { // it failed: the next packet may try again
				e.refreshing = false
				a.whoisCache[ip] = e
			}
			a.whoisMu.Unlock()
		}()
	}
	if ok && age < 5*time.Minute {
		return e.login, e.device
	}
	return a.lookup(ip)
}

func (a *app) lookup(ip string) (string, string) {
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	whois := a.whois
	if whois == nil {
		whois = a.lc.WhoIs
	}
	var res *apitype.WhoIsResponse
	var err error
	for i := 0; i < 3; i++ { // a slow lookup must not drop the owner's own phone
		if res, err = whois(ctx, ip); err == nil || i == 2 {
			break
		}
		select {
		case <-ctx.Done():
			i = 2
		case <-time.After(250 * time.Millisecond):
		}
	}
	if err != nil {
		a.record("whois_failed", "", "", ip, 0, err)
		return "", "" // not cached: retry next time
	}
	if res.UserProfile == nil {
		return "", ""
	}
	device := ""
	if res.Node != nil {
		device = shortName(res.Node.ComputedName, res.Node.Hostinfo.Hostname())
	}
	a.whoisMu.Lock()
	a.whoisCache[ip] = whoisEntry{login: res.UserProfile.LoginName, device: device, at: time.Now()}
	a.whoisMu.Unlock()
	return res.UserProfile.LoginName, device
}

// fromWebPage: a page open in a browser can send requests here too, and they would count as its device's owner's. The browser
// says so in Origin or Sec-Fetch-*; a page that poses as this host by a name has that name in Host. Solinear's own programs
// send neither header and always ask an IP address.
func fromWebPage(r *http.Request) bool {
	for k := range r.Header {
		if k == "Origin" || strings.HasPrefix(k, "Sec-Fetch-") {
			return true
		}
	}
	if strings.HasPrefix(r.UserAgent(), "Mozilla/") { // over plain http an image or a link carries neither header
		return true
	}
	if _, err := netip.ParseAddrPort(r.Host); err == nil {
		return false
	}
	_, err := netip.ParseAddr(strings.Trim(r.Host, "[]"))
	return err != nil
}

// agentGate lets only the owner and listed guests reach the agent (and anyone signed in try a pairing code), and never a
// web page; the agent then decides by role.
func (a *app) agentGate(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if fromWebPage(r) {
			writeJSON(w, 403, map[string]any{"error": "Refused: only Solinear's own apps may ask this computer, not a web page."})
			return
		}
		if !a.pol.allowCall(a.loginOf(r.RemoteAddr), r.Method, r.URL.Path, time.Now()) {
			writeJSON(w, 403, map[string]any{"error": "This device is signed in to a different account."})
			return
		}
		if r.ContentLength > 1<<20 { // the app's web server sets aside as much memory as a request says it has; /peer sends no more than this
			writeJSON(w, 413, map[string]any{"error": "too large"})
			return
		}
		next.ServeHTTP(w, r)
	})
}

// agentServer: whoever reaches the port, known or not, can't hold it with requests that never end or with ever more
// connections. No request takes longer than the 75 s of /peer. A dead phone's idle connections go too, or they would use up its own share.
func agentServer(h http.Handler) *http.Server {
	return &http.Server{Handler: h, ReadHeaderTimeout: 10 * time.Second, ReadTimeout: 2 * time.Minute, IdleTimeout: 2 * time.Minute, ConnState: capPeers(64)}
}

// capPeers closes a device's connections past max; it has 8 kept ones for each of our clients on it (keepAliveTransport).
func capPeers(max int) func(net.Conn, http.ConnState) {
	var mu sync.Mutex
	open, from := map[string]int{}, map[net.Conn]string{} // a closed connection no longer knows its address
	return func(c net.Conn, s http.ConnState) {
		mu.Lock()
		defer mu.Unlock()
		switch s {
		case http.StateNew:
			ip := ""
			if ra := c.RemoteAddr(); ra != nil {
				ip = ipOf(ra.String())
			}
			from[c] = ip
			if open[ip]++; open[ip] > max {
				c.Close()
			}
		case http.StateClosed, http.StateHijacked:
			ip := from[c]
			delete(from, c)
			if open[ip]--; open[ip] <= 0 {
				delete(open, ip)
			}
		}
	}
}

func plainDial(ctx context.Context, network, addr string) (net.Conn, error) {
	var d net.Dialer
	return d.DialContext(ctx, network, addr)
}

func (a *app) setHost(enabled bool, owner, agent, secret string) error {
	var proxy http.Handler
	if enabled {
		target, err := url.Parse("http://" + agent)
		if owner == "" || agent == "" {
			err = errors.New("owner and agent are required")
		}
		if err != nil { // a bad request still ends the old hosting
			a.mu.Lock()
			defer a.mu.Unlock()
			a.setProxy(nil)
			a.closeHost()
			return err
		}
		proxy = agentProxy(target, secret, func(r *http.Request) (string, string) { return a.whoOf(r.RemoteAddr) })
	}
	a.mu.Lock()
	defer a.mu.Unlock()
	a.setProxy(proxy)
	if a.persist != "" {
		if s, ok := a.loadSaved(); ok && (!enabled || !strings.EqualFold(s.Owner, owner)) {
			if err := os.Remove(a.savedPath()); err != nil {
				return err // never claim hosting is off while a restart would turn it back on
			}
		}
		// the app took over from standby: keep the ports, or a stream started at the sign-in screen would drop
		if enabled && a.host != nil && strings.EqualFold(a.hostOwner, owner) {
			return nil
		}
	}
	a.closeHost()
	if !enabled {
		return nil
	}
	return a.listen(owner)
}

// closeHost and listen need a.mu.
func (a *app) closeHost() {
	if a.host != nil {
		a.host.close()
		a.host = nil
	}
}

func (a *app) listen(owner string) error {
	ip4, _ := a.srv.TailscaleIPs()
	if !ip4.IsValid() {
		return errors.New("not connected to the tailnet yet")
	}
	g := &group{}
	a.pol.set(owner, a.pol.guestList())
	ownerOnly := func(remote net.Addr) bool { return a.pol.isOwner(a.loginOf(remote.String())) }
	stream := func(remote net.Addr) bool { return a.pol.allowStream(a.loginOf(remote.String()), time.Now()) }
	fail := func(err error) error { g.close(); return err }
	for _, p := range tcpPorts {
		ln, err := a.srv.Listen("tcp", ":"+strconv.Itoa(p))
		if err != nil {
			return fail(err)
		}
		g.add(ln)
		allow := stream
		if p == webPort {
			allow = ownerOnly // the server's own settings page
		}
		go forwardTCP(ln, plainDial, "127.0.0.1:"+strconv.Itoa(p), allow, a.hostEvents(p))
	}
	for _, p := range udpPorts { // tsnet's ListenPacket needs a concrete tailnet IP, not ":port"
		pc, err := a.srv.ListenPacket("udp", net.JoinHostPort(ip4.String(), strconv.Itoa(p)))
		if err != nil {
			return fail(err)
		}
		g.add(pc)
		go forwardUDP(pc, plainDial, "127.0.0.1:"+strconv.Itoa(p), stream, a.hostEvents(p), 60*time.Second)
	}
	ln, err := a.srv.Listen("tcp", ":"+strconv.Itoa(agentPort))
	if err != nil {
		return fail(err)
	}
	hs := agentServer(a.agentGate(http.HandlerFunc(a.serveAgent)))
	g.add(hs) // closes ln too
	go hs.Serve(ln)
	a.host, a.hostOwner = g, owner
	return nil
}

func (a *app) connect(ip string) (int, error) {
	if _, err := netip.ParseAddr(ip); err != nil {
		return 0, err
	}
	a.disconnect()
	a.mu.Lock()
	defer a.mu.Unlock()
	g := &group{}
	fail := func(err error) (int, error) { g.close(); return 0, err }
	for _, p := range tcpPorts {
		ln, err := net.Listen("tcp", "[::1]:"+strconv.Itoa(p))
		if err != nil {
			return fail(err)
		}
		g.add(ln)
		go forwardTCP(ln, a.srv.Dial, net.JoinHostPort(ip, strconv.Itoa(p)), nil, a.clientEvents(ip, p))
	}
	for _, p := range udpPorts {
		pc, err := net.ListenPacket("udp", "[::1]:"+strconv.Itoa(p))
		if err != nil {
			return fail(err)
		}
		g.add(pc)
		go forwardUDP(pc, a.srv.Dial, net.JoinHostPort(ip, strconv.Itoa(p)), nil, a.clientEvents(ip, p), 60*time.Second)
	}
	a.client = g
	a.clientID++
	go a.warm(ip)
	return a.clientID, nil
}

// warm pings the peer until the path is direct (up to ~10 s), so a stream doesn't start on a relay and switch mid-way.
func (a *app) warm(ip string) {
	to, err := netip.ParseAddr(ip)
	if err != nil || a.lc == nil {
		return
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	for ctx.Err() == nil {
		if res, err := a.lc.Ping(ctx, to, tailcfg.PingDisco); err == nil && res.Err == "" && res.Endpoint != "" {
			return
		}
		select {
		case <-ctx.Done():
		case <-time.After(time.Second):
		}
	}
}

func (a *app) disconnect() { a.disconnectID(0) }

// disconnectID ends the forwarding that connect call id started; 0 = whichever runs. A late call from an ended
// stream so can't cut the next one.
func (a *app) disconnectID(id int) {
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.client != nil && (id == 0 || id == a.clientID) {
		a.client.close()
		a.client = nil
	}
}

// webOpen forwards a fresh 127.0.0.1 TCP port over the tailnet to <ip>:<port>, for a web page of a tailnet device
// that the app shows itself (a NAS's admin page). One at a time: opening another closes the last one.
func (a *app) webOpen(ip string, port int) (int, error) {
	return a.webOpenWith(a.srv.Dial, ip, port)
}

func (a *app) webOpenWith(dial dialFunc, ip string, port int) (int, error) {
	if _, err := netip.ParseAddr(ip); err != nil {
		return 0, err
	}
	if port < 1 || port > 65535 {
		return 0, errors.New("bad port")
	}
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		return 0, err
	}
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.web != nil {
		a.web.close()
	}
	g := &group{}
	g.add(ln)
	a.web = g
	go forwardTCP(ln, dial, net.JoinHostPort(ip, strconv.Itoa(port)), nil, a.clientEvents(ip, port))
	return ln.Addr().(*net.TCPAddr).Port, nil
}

func (a *app) webClose() {
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.web != nil {
		a.web.close()
		a.web = nil
	}
}

func (a *app) peerClient(ip string) *http.Client {
	a.peersMu.Lock()
	defer a.peersMu.Unlock()
	c := a.peers[ip]
	if c == nil {
		c = a.srv.HTTPClient()
		c.Transport.(*http.Transport).MaxIdleConnsPerHost = 8 // see keepAliveTransport
		// a PC shared with us could send our request on to one of ours
		c.CheckRedirect = func(*http.Request, []*http.Request) error {
			return errors.New("the other computer sent the request elsewhere, which Solinear never follows")
		}
		if a.peers == nil {
			a.peers = map[string]*http.Client{}
		}
		a.peers[ip] = c
	}
	return c
}

// netChanged makes the node look at the network again now. Android doesn't let Go watch it (it polls every 10 min),
// so the app calls this when the phone moves between Wi-Fi and mobile.
// rebind: it is another network, so the old sockets are dead; on the same one a re-bind would only disturb a stream.
func (a *app) netChanged(ctx context.Context, rebind bool) error {
	if m, ok := a.srv.Sys().NetMon.GetOK(); ok {
		m.InjectEvent()
	}
	a.peersMu.Lock()
	for _, c := range a.peers {
		c.CloseIdleConnections()
	}
	a.peersMu.Unlock()
	if !rebind {
		return nil
	}
	return a.lc.DebugAction(ctx, "rebind") // the event alone only re-binds when the interface list looks different
}

func shortName(dns, host string) string {
	if n := strings.SplitN(strings.TrimSuffix(dns, "."), ".", 2)[0]; n != "" {
		return n
	}
	return host
}

func firstV4(ips []netip.Addr) string {
	for _, ip := range ips {
		if ip.Is4() {
			return ip.String()
		}
	}
	return ""
}

// relayName is the long DERP region name for a region code ("hkg" -> "Hong Kong"), or nil.
func (a *app) relayName(ctx context.Context, code string) any {
	if dm, err := a.lc.CurrentDERPMap(ctx); err == nil && code != "" {
		for _, r := range dm.Regions {
			if r.RegionCode == code && r.RegionName != "" {
				return r.RegionName
			}
		}
	}
	return nil
}

func (a *app) status(ctx context.Context) (map[string]any, error) {
	st, err := a.lc.Status(ctx)
	if err != nil {
		return nil, err
	}
	state := "Starting"
	switch st.BackendState {
	case "Running", "NeedsLogin":
		state = st.BackendState
	}
	var authURL, self any
	if st.AuthURL != "" {
		authURL = st.AuthURL
	}
	if s := st.Self; s != nil && state == "Running" {
		self = map[string]string{"name": shortName(s.DNSName, s.HostName), "ip": firstV4(s.TailscaleIPs), "login": st.User[s.UserID].LoginName}
	}
	type peer struct {
		Shared    bool   `json:"shared"`
		Owner     string `json:"owner,omitempty"`
		Name      string `json:"name"`
		IP        string `json:"ip"`
		Online    bool   `json:"online"`
		OS        string `json:"os"`
		Direct    bool   `json:"direct"`
		Relay     any    `json:"relay"`
		RelayName any    `json:"relay_name"`
	}
	peers := []peer{}
	for _, p := range st.Peer {
		if ip := firstV4(p.TailscaleIPs); ip != "" {
			pr := peer{Name: shortName(p.DNSName, p.HostName), IP: ip, Online: p.Online, OS: p.OS, Direct: p.CurAddr != ""}
			if st.Self != nil && p.UserID != st.Self.UserID { // another account's machine, shared into this one
				pr.Shared, pr.Owner = true, st.User[p.UserID].LoginName
			}
			if !pr.Direct && p.Relay != "" {
				pr.Relay, pr.RelayName = p.Relay, a.relayName(ctx, p.Relay)
			}
			peers = append(peers, pr)
		}
	}
	sort.Slice(peers, func(i, j int) bool { return peers[i].Name < peers[j].Name })
	return map[string]any{"state": state, "auth_url": authURL, "self": self, "peers": peers, "events": a.eventList()}, nil
}

func (a *app) routes() http.Handler {
	mux := http.NewServeMux()
	reply := func(w http.ResponseWriter, v any, err error) {
		if err != nil {
			writeJSON(w, 500, map[string]any{"error": err.Error()})
			return
		}
		writeJSON(w, 200, v)
	}
	decode := func(w http.ResponseWriter, r *http.Request, v any) bool {
		if json.NewDecoder(r.Body).Decode(v) != nil {
			writeJSON(w, 400, map[string]any{"error": "bad json"})
			return false
		}
		return true
	}
	mux.HandleFunc("GET /status", func(w http.ResponseWriter, r *http.Request) {
		v, err := a.status(r.Context())
		reply(w, v, err)
	})
	mux.HandleFunc("POST /login", func(w http.ResponseWriter, r *http.Request) {
		var authURL any
		st, err := a.lc.Status(r.Context())
		if err == nil && st.BackendState == "Running" {
			reply(w, map[string]any{"auth_url": nil, "running": true}, nil)
			return
		}
		if err == nil {
			if st.AuthURL == "" { // after /logout tsnet won't start a login by itself
				err = a.lc.StartLoginInteractive(r.Context())
			}
			for i := 0; err == nil && i < 40; i++ { // up to ~10s for control to hand out a URL
				if st, err = a.lc.Status(r.Context()); err == nil && st.AuthURL != "" {
					authURL = st.AuthURL
					break
				}
				time.Sleep(250 * time.Millisecond)
			}
		}
		if err == nil && authURL == nil { // no link came: say why instead of looking signed in
			if st.BackendState == "NeedsMachineAuth" {
				err = errors.New("This device is waiting for approval: open Machines in your Tailscale admin console and approve it.")
			} else {
				err = errors.New("Tailscale didn't send a sign-in link. Check your internet connection (or a firewall blocking Tailscale) and try again.")
			}
		}
		reply(w, map[string]any{"auth_url": authURL}, err)
	})
	mux.HandleFunc("POST /logout", func(w http.ResponseWriter, r *http.Request) {
		a.setHost(false, "", "", "")
		a.disconnect()
		a.webClose()
		reply(w, map[string]any{"ok": true}, a.lc.Logout(r.Context()))
	})
	mux.HandleFunc("GET /whois", func(w http.ResponseWriter, r *http.Request) {
		var login any
		if res, err := a.lc.WhoIs(r.Context(), r.URL.Query().Get("ip")); err == nil && res.UserProfile != nil {
			login = res.UserProfile.LoginName
		}
		writeJSON(w, 200, map[string]any{"login": login})
	})
	mux.HandleFunc("GET /ping", func(w http.ResponseWriter, r *http.Request) {
		ip, err := netip.ParseAddr(r.URL.Query().Get("ip"))
		if err != nil {
			writeJSON(w, 400, map[string]any{"error": "bad ip"})
			return
		}
		ctx, cancel := context.WithTimeout(r.Context(), 5*time.Second)
		defer cancel()
		res, err := a.lc.Ping(ctx, ip, tailcfg.PingDisco)
		out := map[string]any{"direct": false, "ms": nil, "relay": nil, "relay_name": nil}
		if err == nil && res.Err == "" {
			out["direct"] = res.Endpoint != ""
			out["ms"] = res.LatencySeconds * 1000
			if res.Endpoint == "" && res.DERPRegionCode != "" {
				out["relay"], out["relay_name"] = res.DERPRegionCode, a.relayName(ctx, res.DERPRegionCode)
			}
		}
		writeJSON(w, 200, out)
	})
	mux.HandleFunc("POST /host", func(w http.ResponseWriter, r *http.Request) {
		var b struct {
			Enabled              bool
			Owner, Agent, Secret string
		}
		if decode(w, r, &b) {
			reply(w, map[string]any{"ok": true}, a.setHost(b.Enabled, b.Owner, b.Agent, b.Secret))
		}
	})
	// the host app's guest list: who from other accounts may reach this host (see policy)
	mux.HandleFunc("POST /guests", func(w http.ResponseWriter, r *http.Request) {
		var b struct{ Guests []Guest }
		if decode(w, r, &b) {
			a.pol.setGuests(b.Guests)
			writeJSON(w, 200, map[string]any{"ok": true})
		}
	})
	if a.persist != "" {
		mux.HandleFunc("GET /attach", a.attach)
		// what the standby agent says about this PC; sent by the app after POST /host
		mux.HandleFunc("POST /standby", func(w http.ResponseWriter, r *http.Request) {
			var b struct{ Info map[string]any }
			if !decode(w, r, &b) {
				return
			}
			a.mu.Lock()
			defer a.mu.Unlock()
			if a.host == nil {
				writeJSON(w, 409, map[string]any{"error": "not hosting"})
				return
			}
			reply(w, map[string]any{"ok": true}, a.save(saved{a.hostOwner, b.Info}))
		})
	}
	mux.HandleFunc("POST /connect", func(w http.ResponseWriter, r *http.Request) {
		var b struct{ IP string }
		if decode(w, r, &b) {
			id, err := a.connect(b.IP)
			reply(w, map[string]any{"ok": true, "id": id}, err)
		}
	})
	mux.HandleFunc("POST /disconnect", func(w http.ResponseWriter, r *http.Request) {
		var b struct{ ID int } // optional: only if that connect is still the current one
		json.NewDecoder(r.Body).Decode(&b)
		a.disconnectID(b.ID)
		writeJSON(w, 200, map[string]any{"ok": true})
	})
	// a tailnet device's web page, shown by the app: a local port that forwards to it
	mux.HandleFunc("POST /web", func(w http.ResponseWriter, r *http.Request) {
		var b struct {
			IP   string
			Port int
		}
		if decode(w, r, &b) {
			port, err := a.webOpen(b.IP, b.Port)
			reply(w, map[string]any{"ok": true, "port": port}, err)
		}
	})
	mux.HandleFunc("POST /web/close", func(w http.ResponseWriter, r *http.Request) {
		a.webClose()
		writeJSON(w, 200, map[string]any{"ok": true})
	})
	mux.HandleFunc("POST /netchange", func(w http.ResponseWriter, r *http.Request) {
		var b struct{ Rebind bool }
		if decode(w, r, &b) {
			reply(w, map[string]any{"ok": true}, a.netChanged(r.Context(), b.Rebind))
		}
	})
	// one datagram to a tailnet peer and its answer: Solinear Waker (waker/) on UDP 9
	mux.HandleFunc("POST /udp", func(w http.ResponseWriter, r *http.Request) {
		var b struct {
			IP   string
			Port int
			Data string
		}
		if !decode(w, r, &b) {
			return
		}
		ip, err := netip.ParseAddr(b.IP)
		if err != nil || b.Port <= 0 || b.Port > 65535 || len(b.Data) > 512 {
			writeJSON(w, 400, map[string]any{"error": "bad request"})
			return
		}
		ctx, cancel := context.WithTimeout(r.Context(), 25*time.Second)
		defer cancel()
		c, err := a.srv.Dial(ctx, "udp", net.JoinHostPort(ip.String(), strconv.Itoa(b.Port)))
		if err != nil {
			writeJSON(w, 502, map[string]any{"error": err.Error()})
			return
		}
		defer c.Close()
		buf := make([]byte, 512)
		// resend until it answers: the first packet may go while the WireGuard handshake is still on
		// up to ~18 s: a relayed path to a microcontroller can take seconds per round trip
		for try := 0; try < 6; try++ {
			c.Write([]byte(b.Data))
			c.SetReadDeadline(time.Now().Add(3 * time.Second))
			if n, err := c.Read(buf); err == nil {
				writeJSON(w, 200, map[string]any{"reply": string(buf[:n])})
				return
			}
		}
		writeJSON(w, 504, map[string]any{"error": "no answer"})
	})
	mux.HandleFunc("/peer/{ip}/agent/{path...}", func(w http.ResponseWriter, r *http.Request) {
		ip, err := netip.ParseAddr(r.PathValue("ip"))
		if err != nil {
			writeJSON(w, 400, map[string]any{"error": "bad ip"})
			return
		}
		u := "http://" + net.JoinHostPort(ip.String(), strconv.Itoa(agentPort)) + "/" + r.PathValue("path")
		if r.URL.RawQuery != "" {
			u += "?" + r.URL.RawQuery
		}
		ctx, cancel := context.WithTimeout(r.Context(), 75*time.Second) // a guest's first call waits up to 60 s for the owner
		defer cancel()
		// buffered, so the request carries a Content-Length: older (Python) agents ignore chunked bodies
		// 1 MB: a file chunk (files.rs) or clipboard text; past that refuse, never pass on a cut-off body
		body, err := io.ReadAll(io.LimitReader(r.Body, 1<<20+1))
		if err != nil {
			writeJSON(w, 400, map[string]any{"error": "bad body"})
			return
		}
		if len(body) > 1<<20 {
			writeJSON(w, 413, map[string]any{"error": "too large"})
			return
		}
		req, _ := http.NewRequestWithContext(ctx, r.Method, u, bytes.NewReader(body))
		if ct := r.Header.Get("Content-Type"); ct != "" {
			req.Header.Set("Content-Type", ct)
		}
		hc := a.peerClient(ip.String())
		resp, err := hc.Do(req)
		if err != nil {
			hc.CloseIdleConnections() // after sleep or a host restart the kept ones are dead, and each would eat a whole timeout
			writeJSON(w, 502, map[string]any{"error": err.Error()})
			return
		}
		defer resp.Body.Close()
		for _, k := range []string{"Content-Type", "X-Wallpaper-Id"} { // the id tells the caller whether its copy is old
			if v := resp.Header.Get(k); v != "" {
				w.Header().Set(k, v)
			}
		}
		w.WriteHeader(resp.StatusCode)
		io.Copy(w, resp.Body)
	})
	return mux
}

// Options for Start. State and Token are required.
type Options struct {
	State, Hostname, Control, Token, LoginServer string
	Port                                         int
	Logf                                         func(format string, args ...any)
	Persist                                      bool // service mode: remember hosting across restarts (standby.go)
}

// Node is a running tailnet node with its control API listening on Addr.
type Node struct {
	Addr net.Addr
	a    *app
	ln   net.Listener
	done chan struct{}
}

// Start brings up the tailnet node and serves the control API (Bearer Token) on Control.
func Start(o Options) (*Node, error) {
	if o.State == "" || o.Token == "" {
		return nil, errors.New("state and token are required")
	}
	srv := &tsnet.Server{Dir: o.State, Hostname: o.Hostname, ControlURL: o.LoginServer, Port: uint16(o.Port), Logf: o.Logf}
	if err := srv.Start(); err != nil {
		return nil, err
	}
	lc, err := srv.LocalClient()
	if err != nil {
		srv.Close()
		return nil, err
	}
	ln, err := net.Listen("tcp", o.Control)
	if err != nil {
		srv.Close()
		return nil, err
	}
	a := &app{srv: srv, lc: lc, whoisCache: map[string]whoisEntry{}}
	n := &Node{Addr: ln.Addr(), a: a, ln: ln, done: make(chan struct{})}
	if o.Persist {
		a.persist = o.State
		go func() {
			for !a.restore() {
				select {
				case <-n.done:
					return
				case <-time.After(2 * time.Second):
				}
			}
		}()
	}
	go http.Serve(ln, requireToken(o.Token, a.routes()))
	return n, nil
}

// Close stops hosting, forwarding, the control API and the node.
func (n *Node) Close() {
	close(n.done)
	n.ln.Close()
	n.a.mu.Lock()
	n.a.closeHost() // not setHost(false): a stopping service must host again next boot
	n.a.mu.Unlock()
	n.a.disconnect()
	n.a.webClose()
	n.a.srv.Close()
}

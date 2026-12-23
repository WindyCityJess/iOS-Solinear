package node

import (
	"bytes"
	"context"
	"errors"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"runtime"
	"strings"
	"sync"
	"testing"
	"time"

	"tailscale.com/client/tailscale/apitype"
	"tailscale.com/tailcfg"
	"tailscale.com/tsnet"
)

func TestRequireToken(t *testing.T) {
	h := requireToken("s3cret", http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(204) }))
	for auth, want := range map[string]int{"": 401, "Bearer nope": 401, "s3cret": 401, "Bearer s3cret": 204} {
		r := httptest.NewRequest("GET", "/status", nil)
		if auth != "" {
			r.Header.Set("Authorization", auth)
		}
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		if w.Code != want {
			t.Errorf("auth %q: got %d want %d", auth, w.Code, want)
		}
	}
}

func TestAgentProxyHeaders(t *testing.T) {
	var got http.Header
	agent := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { got = r.Header.Clone() }))
	defer agent.Close()
	target, _ := url.Parse(agent.URL)

	for _, login := range []string{"me@x.com", ""} {
		p := httptest.NewServer(agentProxy(target, "sec", func(*http.Request) (string, string) { return login, "dev-" + login }))
		req, _ := http.NewRequest("GET", p.URL+"/info", nil)
		req.Header.Set("X-Solinear-Login", "owner@evil")
		req.Header.Set("x-solinear-secret", "guess")
		req.Header.Set("X-Solinear-Other", "1")
		req.Header.Set("X-Keep", "yes")
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		resp.Body.Close()
		p.Close()
		if got.Get("X-Solinear-Device") != "dev-"+login || got.Get("X-Solinear-Login") != login || got.Get("X-Solinear-Secret") != "sec" ||
			got.Get("X-Solinear-Other") != "" || got.Get("X-Keep") != "yes" {
			t.Errorf("login %q: bad headers %v", login, got)
		}
		if len(got.Values("X-Solinear-Login")) != 1 {
			t.Errorf("duplicate login header: %v", got.Values("X-Solinear-Login"))
		}
	}
}

func udpEcho(t *testing.T, prefix string) (addr string, stop func()) {
	pc, err := net.ListenPacket("udp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	go func() {
		b := make([]byte, 2048)
		for {
			n, from, err := pc.ReadFrom(b)
			if err != nil {
				return
			}
			pc.WriteTo(append([]byte(prefix), b[:n]...), from)
		}
	}()
	return pc.LocalAddr().String(), func() { pc.Close() }
}

func TestForwardUDP(t *testing.T) {
	backend, stop := udpEcho(t, "echo:")
	defer stop()
	front, _ := net.ListenPacket("udp", "127.0.0.1:0")
	defer front.Close()
	go forwardUDP(front, plainDial, backend, nil, nil, 300*time.Millisecond)

	ask := func(msg string) string {
		c, err := net.Dial("udp", front.LocalAddr().String())
		if err != nil {
			t.Fatal(err)
		}
		defer c.Close()
		c.SetDeadline(time.Now().Add(2 * time.Second))
		c.Write([]byte(msg))
		b := make([]byte, 64)
		n, err := c.Read(b)
		if err != nil {
			t.Fatal(err)
		}
		return string(b[:n])
	}
	// two independent remotes each get their own reply
	if a, b := ask("one"), ask("two"); a != "echo:one" || b != "echo:two" {
		t.Fatalf("got %q %q", a, b)
	}

	// same remote, several packets, one session; then idle expiry and a fresh session works
	c, _ := net.Dial("udp", front.LocalAddr().String())
	defer c.Close()
	c.SetDeadline(time.Now().Add(3 * time.Second))
	b := make([]byte, 64)
	for _, m := range []string{"a", "b"} {
		c.Write([]byte(m))
		n, err := c.Read(b)
		if err != nil || string(b[:n]) != "echo:"+m {
			t.Fatalf("got %q %v", b[:n], err)
		}
	}
	time.Sleep(600 * time.Millisecond)
	c.Write([]byte("c"))
	if n, err := c.Read(b); err != nil || string(b[:n]) != "echo:c" {
		t.Fatalf("after idle: %q %v", b[:n], err)
	}
}

func TestForwardUDPDeniesAndFailedDial(t *testing.T) {
	backend, stop := udpEcho(t, "")
	defer stop()
	front, _ := net.ListenPacket("udp", "127.0.0.1:0")
	defer front.Close()
	go forwardUDP(front, plainDial, backend, func(net.Addr) bool { return false }, nil, time.Second)
	c, _ := net.Dial("udp", front.LocalAddr().String())
	defer c.Close()
	c.SetReadDeadline(time.Now().Add(300 * time.Millisecond))
	c.Write([]byte("x"))
	if _, err := c.Read(make([]byte, 8)); err == nil {
		t.Fatal("denied packet was forwarded")
	}
}

func TestForwardTCP(t *testing.T) {
	back, _ := net.Listen("tcp", "127.0.0.1:0")
	defer back.Close()
	go func() {
		for {
			c, err := back.Accept()
			if err != nil {
				return
			}
			go func() { io.Copy(c, c); c.Close() }()
		}
	}()
	for _, allow := range []bool{true, false} {
		front, _ := net.Listen("tcp", "127.0.0.1:0")
		go forwardTCP(front, func(ctx context.Context, n, a string) (net.Conn, error) { return plainDial(ctx, n, a) },
			back.Addr().String(), func(net.Addr) bool { return allow }, nil)
		c, err := net.Dial("tcp", front.Addr().String())
		if err != nil {
			t.Fatal(err)
		}
		c.SetDeadline(time.Now().Add(time.Second))
		c.Write([]byte("hi"))
		b := make([]byte, 2)
		_, err = io.ReadFull(c, b)
		if allow && (err != nil || string(b) != "hi") {
			t.Fatalf("allowed: %q %v", b, err)
		}
		if !allow && err == nil {
			t.Fatal("denied connection was forwarded")
		}
		c.Close()
		front.Close()
	}
}

func TestGuestPolicy(t *testing.T) {
	now := time.Unix(1000, 0)
	var p policy
	p.set("Owner@x.com", []Guest{
		{Login: "friend@y.com", Admit: 2000},
		{Login: "waiting@y.com"},                        // listed, not admitted: agent only
		{Login: "old@y.com", Expires: 999, Admit: 2000}, // expired
		{Login: "late@y.com", Expires: 1001, Admit: 2000},
	})
	type want struct{ agent, stream bool }
	for login, w := range map[string]want{
		"owner@x.com":    {true, true}, // any case
		"OWNER@x.com":    {true, true},
		"friend@y.com":   {true, true},
		"Friend@Y.com":   {true, true},
		"waiting@y.com":  {true, false},
		"old@y.com":      {false, false},
		"late@y.com":     {true, true},
		"stranger@z.com": {false, false},
		"":               {false, false},
	} {
		if g := p.allowAgent(login, now); g != w.agent {
			t.Errorf("%q agent: got %v", login, g)
		}
		if g := p.allowStream(login, now); g != w.stream {
			t.Errorf("%q stream: got %v", login, g)
		}
	}
	// the admission runs out, and so does the guest
	if p.allowStream("friend@y.com", time.Unix(2000, 0)) || p.allowAgent("late@y.com", time.Unix(1001, 0)) {
		t.Error("expiry not honoured")
	}
	// a new list replaces the old one (Remove)
	p.setGuests(nil)
	if p.allowAgent("friend@y.com", now) || !p.allowAgent("owner@x.com", now) {
		t.Error("remove did not take")
	}
	// no owner set: nobody, not even the empty login
	var q policy
	if q.allowAgent("", now) || q.isOwner("") {
		t.Error("empty owner matched")
	}
	// a tagged host: its login is every tagged device's
	q.set("tagged-devices", nil)
	if q.isOwner("tagged-devices") || q.allowAgent("Tagged-Devices", now) || q.allowStream("tagged-devices", now) ||
		q.allowCall("tagged-devices", "GET", "/info", now) || q.allowCall("tagged-devices", "GET", "/wallpaper", now) {
		t.Error("a tagged device passed as the owner")
	}
}

func TestPairCodeIsTheOnlyPathOpenToOtherAccounts(t *testing.T) {
	now := time.Unix(1000, 0)
	var p policy
	p.set("owner@x.com", []Guest{{Login: "friend@y.com"}, {Login: "old@y.com", Expires: 999}})
	for _, login := range []string{"stranger@z.com", "old@y.com"} { // unlisted, or a guest whose time is up
		if !p.allowCall(login, "POST", "/pair-code", now) {
			t.Errorf("%q: pairing code refused", login)
		}
		for _, c := range [][2]string{{"GET", "/pair-code"}, {"POST", "/pair-code/"}, {"POST", "/pair-code/x"}, {"POST", "//pair-code"},
			{"POST", "/pair"}, {"POST", "/session"}, {"GET", "/info"}, {"POST", "/ai/run"}, {"POST", "/"}} {
			if p.allowCall(login, c[0], c[1], now) {
				t.Errorf("%q: %s %s allowed", login, c[0], c[1])
			}
		}
	}
	if p.allowCall("", "POST", "/pair-code", now) { // nobody Tailscale knows
		t.Error("empty login allowed")
	}
	// the owner and listed guests reach everything as before (the agent refuses the owner's own code)
	if !p.allowCall("owner@x.com", "POST", "/ai/run", now) || !p.allowCall("friend@y.com", "GET", "/info", now) {
		t.Error("owner or guest refused")
	}
	var q policy // not hosting for anyone
	if q.allowCall("stranger@z.com", "POST", "/pair-code", now) {
		t.Error("no owner, still allowed")
	}
}

func TestEventRing(t *testing.T) {
	a := &app{}
	for i := 0; i < 25; i++ {
		a.record("denied", "", "", "100.1.1.1", 1000+i, nil)
	}
	ev := a.eventList()
	if len(ev) != maxEvents || ev[0].Port != 1005 || ev[maxEvents-1].Port != 1024 {
		t.Fatalf("ring: %d events, first %d last %d", len(ev), ev[0].Port, ev[len(ev)-1].Port)
	}
	a.record("denied", "", "", "100.1.1.1", 1024, nil) // same ip/port/kind within 30 s
	a.record("dial_failed", "", "", "100.1.1.1", 1024, errors.New("boom"))
	ev = a.eventList()
	if last := ev[len(ev)-1]; len(ev) != maxEvents || last.Kind != "dial_failed" || last.Error != "boom" {
		t.Fatalf("dedup/kind: %+v", last)
	}
}

func TestForwardTCPEvents(t *testing.T) {
	var kinds []string
	var mu sync.Mutex
	on := func(kind string, _ net.Addr, err error) {
		mu.Lock()
		kinds = append(kinds, kind)
		mu.Unlock()
		if kind == "dial_failed" && err == nil {
			t.Error("dial_failed without error")
		}
	}
	for _, allow := range []bool{false, true} {
		front, _ := net.Listen("tcp", "127.0.0.1:0")
		dead, _ := net.Listen("tcp", "127.0.0.1:0") // nothing listens here once closed
		deadAddr := dead.Addr().String()
		dead.Close()
		go forwardTCP(front, plainDial, deadAddr, func(net.Addr) bool { return allow }, on)
		c, _ := net.Dial("tcp", front.Addr().String())
		c.SetDeadline(time.Now().Add(time.Second))
		c.Read(make([]byte, 1)) // returns when the host closes us
		c.Close()
		front.Close()
	}
	mu.Lock()
	defer mu.Unlock()
	if len(kinds) != 2 || kinds[0] != "denied" || kinds[1] != "dial_failed" {
		t.Fatalf("events: %v", kinds)
	}
}

func TestWhoOfRetries(t *testing.T) {
	calls := 0
	a := &app{whoisCache: map[string]whoisEntry{}, whois: func(context.Context, string) (*apitype.WhoIsResponse, error) {
		if calls++; calls < 3 {
			return nil, errors.New("slow")
		}
		return &apitype.WhoIsResponse{UserProfile: &tailcfg.UserProfile{LoginName: "o@x.com"}}, nil
	}}
	if l, _ := a.whoOf("100.1.1.1:5"); l != "o@x.com" || calls != 3 {
		t.Fatalf("login %q after %d calls", l, calls)
	}
	a.whoisCache = map[string]whoisEntry{}
	a.whois = func(context.Context, string) (*apitype.WhoIsResponse, error) { return nil, errors.New("down") }
	if l, _ := a.whoOf("100.1.1.2"); l != "" || a.eventList()[0].Kind != "whois_failed" {
		t.Fatalf("failure: %q %+v", l, a.eventList())
	}
}

func TestBigBuffers(t *testing.T) {
	bigBuffers(struct{}{}) // no setters: must be a no-op
	c, err := net.ListenPacket("udp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	bigBuffers(c)
	if runtime.GOOS != "windows" {
		return // Linux doubles/clamps SO_RCVBUF; not panicking is the portable check
	}
	if got, err := rcvbuf(c.(*net.UDPConn)); err != nil || got < 4<<20 {
		t.Errorf("SO_RCVBUF = %d, %v; want >= 4 MiB", got, err)
	}
}

// The desktop wallpaper: the owner's devices get the picture and its id; a guest (even one admitted to stream), another
// account and an unknown caller are refused before the agent is asked.
func TestWallpaperIsOwnerOnly(t *testing.T) {
	jpeg := []byte("\xff\xd8 a picture \xff\xd9")
	hits := 0
	agent := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/wallpaper" {
			hits++
			w.Header().Set("Content-Type", "image/jpeg")
			w.Header().Set("X-Wallpaper-Id", "0123abcd")
			w.Write(jpeg)
			return
		}
		writeJSON(w, 200, map[string]any{"name": "PC"})
	}))
	defer agent.Close()
	target, _ := url.Parse(agent.URL)
	logins := map[string]string{"100.1.1.1": "Owner@x.com", "100.1.1.2": "friend@y.com", "100.1.1.3": "stranger@z.com"}
	a := &app{whoisCache: map[string]whoisEntry{}, whois: func(_ context.Context, ip string) (*apitype.WhoIsResponse, error) {
		l, ok := logins[ip]
		if !ok {
			return nil, errors.New("unknown")
		}
		return &apitype.WhoIsResponse{UserProfile: &tailcfg.UserProfile{LoginName: l}}, nil
	}}
	a.pol.set("owner@x.com", []Guest{{Login: "friend@y.com", Admit: time.Now().Unix() + 3600}})
	gate := a.agentGate(agentProxy(target, "s", func(r *http.Request) (string, string) { return a.whoOf(r.RemoteAddr) }))
	get := func(from, path string) *httptest.ResponseRecorder {
		r := httptest.NewRequest("GET", path, nil)
		r.RemoteAddr, r.Host = from+":5", "100.1.1.9:57980"
		w := httptest.NewRecorder()
		gate.ServeHTTP(w, r)
		return w
	}
	w := get("100.1.1.1", "/wallpaper")
	if w.Code != 200 || w.Header().Get("Content-Type") != "image/jpeg" || w.Header().Get("X-Wallpaper-Id") != "0123abcd" || !bytes.Equal(w.Body.Bytes(), jpeg) {
		t.Fatalf("owner: %d %v %q", w.Code, w.Header(), w.Body.String())
	}
	hits = 0
	for _, from := range []string{"100.1.1.2", "100.1.1.3", "100.1.1.4"} {
		for _, path := range []string{"/wallpaper", "/wallpaper/", "//wallpaper", "/x/../wallpaper", "/wallpaper?x=1"} {
			if w := get(from, path); w.Code != 403 || bytes.Contains(w.Body.Bytes(), jpeg) || w.Header().Get("X-Wallpaper-Id") != "" {
				t.Errorf("%s GET %s: %d %q", from, path, w.Code, w.Body.String())
			}
		}
	}
	if hits != 0 {
		t.Errorf("the agent was asked %d times for a caller who is not the owner", hits)
	}
	if w := get("100.1.1.2", "/info"); w.Code != 200 { // the guest still reaches the rest
		t.Errorf("guest /info: %d", w.Code)
	}

	// the client side: the helper hands the picture and its id on to the app
	a.peers = map[string]*http.Client{"100.1.1.9": {Transport: &http.Transport{DialContext: func(ctx context.Context, network, _ string) (net.Conn, error) {
		return plainDial(ctx, network, target.Host)
	}}}}
	w = httptest.NewRecorder()
	a.routes().ServeHTTP(w, httptest.NewRequest("GET", "/peer/100.1.1.9/agent/wallpaper", nil))
	if w.Code != 200 || w.Header().Get("Content-Type") != "image/jpeg" || w.Header().Get("X-Wallpaper-Id") != "0123abcd" || !bytes.Equal(w.Body.Bytes(), jpeg) {
		t.Fatalf("relay: %d %v", w.Code, w.Header())
	}
}

func TestWebOpen(t *testing.T) {
	back, _ := net.Listen("tcp", "127.0.0.1:0")
	defer back.Close()
	go func() {
		for {
			c, err := back.Accept()
			if err != nil {
				return
			}
			go func() { io.Copy(c, c); c.Close() }()
		}
	}()
	a := &app{}
	backPort := back.Addr().(*net.TCPAddr).Port
	echo := func(port int) error {
		c, err := net.DialTimeout("tcp", net.JoinHostPort("127.0.0.1", itoa(port)), time.Second)
		if err != nil {
			return err
		}
		defer c.Close()
		c.SetDeadline(time.Now().Add(time.Second))
		c.Write([]byte("hi"))
		b := make([]byte, 2)
		if _, err := io.ReadFull(c, b); err != nil {
			return err
		}
		if string(b) != "hi" {
			return errors.New("wrong echo")
		}
		return nil
	}
	first, err := a.webOpenWith(plainDial, "127.0.0.1", backPort)
	if err != nil || first == 0 {
		t.Fatal("open:", first, err)
	}
	if err := echo(first); err != nil {
		t.Fatal("first forward:", err)
	}
	second, err := a.webOpenWith(plainDial, "127.0.0.1", backPort)
	if err != nil {
		t.Fatal("second open:", err)
	}
	if err := echo(second); err != nil {
		t.Fatal("second forward:", err)
	}
	if echo(first) == nil {
		t.Fatal("the first port still forwards after another page was opened")
	}
	a.webClose()
	if echo(second) == nil {
		t.Fatal("the port still forwards after webClose")
	}
	if _, err := a.webOpenWith(plainDial, "nas.local", 5001); err == nil {
		t.Fatal("a name was taken for an address")
	}
	if _, err := a.webOpenWith(plainDial, "127.0.0.1", 0); err == nil {
		t.Fatal("port 0 was accepted")
	}
}

func itoa(n int) string {
	if n == 0 {
		return "0"
	}
	var b []byte
	for ; n > 0; n /= 10 {
		b = append([]byte{byte('0' + n%10)}, b...)
	}
	return string(b)
}

func TestAWebPageNeverPassesAsTheOwner(t *testing.T) {
	a := &app{whoisCache: map[string]whoisEntry{"100.1.1.1": {login: "owner@x.com", at: time.Now()}}}
	a.pol.set("owner@x.com", nil)
	gate := a.agentGate(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(200) }))
	for _, c := range []struct {
		host, header string
		want         int
	}{
		{"100.1.1.9:57980", "", 200}, {"100.1.1.9", "", 200}, {"[fd7a:115c::9]:57980", "", 200}, {"[fd7a:115c::9]", "", 200},
		{"100.1.1.9:57980", "Origin", 403}, {"100.1.1.9:57980", "Sec-Fetch-Site", 403}, {"100.1.1.9:57980", "sec-fetch-mode", 403},
		{"100.1.1.9:57980", "User-Agent", 403},
		{"pc.example.com:57980", "", 403}, {"localhost:57980", "", 403}, {"", "", 403},
	} {
		r := httptest.NewRequest("POST", "/action", nil)
		r.RemoteAddr, r.Host = "100.1.1.1:5", c.host
		if c.header != "" {
			r.Header.Set(c.header, "Mozilla/5.0")
		}
		w := httptest.NewRecorder()
		gate.ServeHTTP(w, r)
		if w.Code != c.want {
			t.Errorf("Host %q with %q: %d, want %d: a web page must not count as the owner, Solinear's own apps must get through", c.host, c.header, w.Code, c.want)
		}
	}
}

func TestARedirectIsNeverFollowed(t *testing.T) {
	asked := 0
	other := httptest.NewServer(http.HandlerFunc(func(http.ResponseWriter, *http.Request) { asked++ }))
	defer other.Close()
	a := &app{srv: &tsnet.Server{}}
	for _, code := range []int{302, 307} { // 307 would carry the body along
		shared := httptest.NewServer(http.RedirectHandler(other.URL, code))
		defer shared.Close()
		a.peers = nil
		a.peerClient("100.1.1.9").Transport = &http.Transport{DialContext: func(ctx context.Context, network, addr string) (net.Conn, error) {
			if strings.HasPrefix(addr, "100.1.1.9:") {
				addr = strings.TrimPrefix(shared.URL, "http://")
			}
			return plainDial(ctx, network, addr)
		}}
		w := httptest.NewRecorder()
		a.routes().ServeHTTP(w, httptest.NewRequest("POST", "/peer/100.1.1.9/agent/action", strings.NewReader("{}")))
		if w.Code != 502 || !strings.Contains(w.Body.String(), "never follows") {
			t.Errorf("%d: got %d %s, want 502 and the reason", code, w.Code, w.Body.String())
		}
	}
	if asked != 0 {
		t.Errorf("the other computer was asked %d times: a shared PC must not steer our requests", asked)
	}
}

func TestOneDeviceCannotUseUpTheAgent(t *testing.T) {
	hs := agentServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { io.WriteString(w, "hi") }))
	if hs.ReadHeaderTimeout <= 0 || hs.ReadTimeout < 75*time.Second || hs.IdleTimeout <= 0 {
		t.Errorf("a request that never ends must time out, one of 75 s must not: %v %v %v", hs.ReadHeaderTimeout, hs.ReadTimeout, hs.IdleTimeout)
	}
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	go hs.Serve(ln)
	defer hs.Close()
	ask := func() (net.Conn, bool) { // a connection that stays open, and whether it was answered
		c, err := net.Dial("tcp", ln.Addr().String())
		if err != nil {
			t.Fatal(err)
		}
		c.SetDeadline(time.Now().Add(5 * time.Second))
		io.WriteString(c, "GET / HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")
		n, _ := c.Read(make([]byte, 1))
		return c, n == 1
	}
	var held []net.Conn
	for i := 0; i < 64; i++ {
		c, ok := ask()
		defer c.Close()
		if !ok {
			t.Fatalf("connection %d refused: a device may have 64", i+1)
		}
		held = append(held, c)
	}
	if c, ok := ask(); ok {
		c.Close()
		t.Error("connection 65 was answered: one device must not hold any number")
	}
	held[0].Close()
	for i := 0; i < 100; i++ { // the server notices a moment later
		c, ok := ask()
		c.Close()
		if ok {
			return
		}
		time.Sleep(20 * time.Millisecond)
	}
	t.Error("a closed connection still counts: the device is locked out for good")
}

func TestAHugeBodyNeverReachesTheApp(t *testing.T) {
	a := &app{whoisCache: map[string]whoisEntry{"100.1.1.3": {login: "stranger@z.com", at: time.Now()}}}
	a.pol.set("owner@x.com", nil)
	gate := a.agentGate(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(200) }))
	for size, want := range map[int64]int{1 << 20: 200, 1<<20 + 1: 413, 1 << 50: 413} {
		r := httptest.NewRequest("POST", "/pair-code", nil)
		r.RemoteAddr, r.Host, r.ContentLength = "100.1.1.3:5", "100.1.1.9:57980", size
		w := httptest.NewRecorder()
		gate.ServeHTTP(w, r)
		if w.Code != want {
			t.Errorf("%d bytes announced: %d, want %d: the app would set aside that much memory", size, w.Code, want)
		}
	}
}

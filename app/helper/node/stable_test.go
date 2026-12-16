package node

import (
	"context"
	"testing"
	"time"

	"tailscale.com/client/tailscale/apitype"
	"tailscale.com/tailcfg"
	"tailscale.com/tsnet"
)

func TestNetChange(t *testing.T) {
	// a control server nobody runs: the node starts but never signs in
	srv := &tsnet.Server{Dir: t.TempDir(), Hostname: "test", ControlURL: "http://127.0.0.1:1", Logf: func(string, ...any) {}}
	if err := srv.Start(); err != nil {
		t.Fatal(err)
	}
	defer srv.Close()
	var err error
	a := &app{srv: srv}
	if a.lc, err = srv.LocalClient(); err != nil {
		t.Fatal(err)
	}
	for _, rebind := range []bool{false, true} {
		if err := a.netChanged(context.Background(), rebind); err != nil {
			t.Fatal("netchange:", err)
		}
	}
	if a.peerClient("100.1.1.1") != a.peerClient("100.1.1.1") || a.peerClient("100.1.1.1") == a.peerClient("100.1.1.2") {
		t.Fatal("one client per peer")
	}
}

// A slow lookup must not hold up packets from a caller we already know.
func TestWhoOfRefreshDoesNotBlock(t *testing.T) {
	release, called := make(chan struct{}), make(chan struct{}, 10)
	a := &app{whois: func(context.Context, string) (*apitype.WhoIsResponse, error) {
		called <- struct{}{}
		<-release
		return &apitype.WhoIsResponse{UserProfile: &tailcfg.UserProfile{LoginName: "new@x.com"}}, nil
	}}
	a.whoisCache = map[string]whoisEntry{"100.1.1.1": {login: "o@x.com", at: time.Now().Add(-2 * time.Minute)}}
	for i := 0; i < 100; i++ {
		if l, _ := a.whoOf("100.1.1.1:5"); l != "o@x.com" {
			t.Fatalf("got %q", l)
		}
	}
	<-called
	close(release)
	for i := 0; i < 100; i++ {
		if l, _ := a.whoOf("100.1.1.1:5"); l == "new@x.com" {
			if len(called) != 0 {
				t.Fatal("more than one lookup at a time")
			}
			return
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatal("never refreshed")
}

// The end of an old stream must not cut the one that replaced it.
func TestLateDisconnect(t *testing.T) {
	a := &app{client: &group{}, clientID: 2}
	a.disconnectID(1)
	if a.client == nil {
		t.Fatal("an old id closed the current forwarding")
	}
	a.disconnectID(2)
	if a.client != nil {
		t.Fatal("the current id did not close it")
	}
}

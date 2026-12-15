package node

import (
	"context"
	"testing"
	"time"

	"gvisor.dev/gvisor/pkg/tcpip"
	"tailscale.com/client/tailscale/apitype"
	"tailscale.com/tailcfg"
	"tailscale.com/tsnet"
	"tailscale.com/wgengine/netstack"
)

func TestBigTailnetBuffers(t *testing.T) {
	// a control server nobody runs: the node starts but never signs in
	srv := &tsnet.Server{Dir: t.TempDir(), Hostname: "test", ControlURL: "http://127.0.0.1:1", Logf: func(string, ...any) {}}
	if err := srv.Start(); err != nil {
		t.Fatal(err)
	}
	defer srv.Close()
	if err := bigTailnetBuffers(srv); err != nil {
		t.Fatal(err)
	}
	s, err := stackOf(srv.Sys().Netstack.Get().(*netstack.Impl))
	if err != nil {
		t.Fatal(err)
	}
	var o tcpip.ReceiveBufferSizeOption
	if e := s.Option(&o); e != nil || o.Default != 4<<20 {
		t.Fatalf("buffer %+v %v", o, e)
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

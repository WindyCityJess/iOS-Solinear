package node

import (
	"errors"
	"reflect"
	"unsafe"

	"gvisor.dev/gvisor/pkg/tcpip"
	"gvisor.dev/gvisor/pkg/tcpip/stack"
	"tailscale.com/tsnet"
	"tailscale.com/wgengine/netstack"
)

// bigTailnetBuffers does for the tailnet side what bigBuffers does for OS sockets: gVisor's UDP default is 212 KiB,
// less than one keyframe at high bitrates. Applies to sockets opened after the call; TCP has its own setting.
// shortcut: tsnet does not expose its stack, so this reads a private field; TestBigTailnetBuffers fails if a tailscale update renames it.
func bigTailnetBuffers(srv *tsnet.Server) error {
	ns, ok := srv.Sys().Netstack.GetOK()
	if !ok {
		return errors.New("no netstack")
	}
	impl, ok := ns.(*netstack.Impl)
	if !ok {
		return errors.New("unexpected netstack type")
	}
	s, err := stackOf(impl)
	if err != nil {
		return err
	}
	if e := s.SetOption(tcpip.ReceiveBufferSizeOption{Min: 4 << 10, Default: 4 << 20, Max: 4 << 20}); e != nil {
		return errors.New(e.String())
	}
	return nil
}

func stackOf(impl *netstack.Impl) (*stack.Stack, error) {
	f := reflect.ValueOf(impl).Elem().FieldByName("ipstack")
	if !f.IsValid() || f.Type() != reflect.TypeOf((*stack.Stack)(nil)) || f.IsNil() {
		return nil, errors.New("tailscale's netstack changed: no ipstack")
	}
	return (*stack.Stack)(unsafe.Pointer(f.Pointer())), nil
}

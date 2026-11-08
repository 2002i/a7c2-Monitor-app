package mobile

import (
	"github.com/knallli/alpha2go/ptpip"
	"testing"
)

func TestAllowedRequiresWritableCameraConstraint(t *testing.T) {
	p := ptpip.SonyProp{Writable: true, Enabled: 1, Type: 4, Form: 2, Settable: []ptpip.SonyValue{{Int: 100}, {Int: 200}}}
	if !allowed(p, 100) || allowed(p, 300) {
		t.Fatal("must honor enumerated values")
	}
	p.Enabled = 2
	if allowed(p, 100) {
		t.Fatal("display-only property must not be written")
	}
	p.Enabled = 1
	p.Form = 1
	p.Min.Int = 100
	p.Max.Int = 800
	p.Step.Int = 100
	if !allowed(p, 400) || allowed(p, 450) || allowed(p, 900) {
		t.Fatal("must honor range and step")
	}
	p.Form = 0
	if allowed(p, 400) {
		t.Fatal("unknown constraints must not be guessed")
	}
}
func TestImageBufferLimit(t *testing.T) {
	b := &limitedBuffer{max: 4}
	if _, e := b.Write([]byte{1, 2, 3}); e != nil {
		t.Fatal(e)
	}
	if _, e := b.Write([]byte{4, 5}); e == nil {
		t.Fatal("must reject oversized transfer")
	}
	if b.Len() != 3 {
		t.Fatal("must not partially append rejected chunk")
	}
}
func TestDisconnectedSession(t *testing.T) {
	s := NewClient()
	if _, _, e := s.session(); e == nil {
		t.Fatal("session must reject missing connection")
	}
	s.Close()
	s.Close()
}
func TestNoLiveURLOrUnknownSettingExposure(t *testing.T) {
	for _, code := range []uint16{0xD278, 0xDEAD} {
		if _, _, ok := exposed(ptpip.SonyProp{Code: code}); ok {
			t.Fatal("URLs and unknown settings must not be exposed")
		}
	}
}

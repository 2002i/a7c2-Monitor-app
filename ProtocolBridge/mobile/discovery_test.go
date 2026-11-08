package mobile

import (
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestDiscoveryReadsActualNameOnlyFromSelectedCamera(t *testing.T) {
	requests := 0
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		requests++
		w.Write([]byte(`<root xmlns="urn:schemas-upnp-org:device-1-0"><device><friendlyName>lido</friendlyName><manufacturer>Sony Corporation</manufacturer></device></root>`))
	}))
	defer server.Close()
	ip := net.ParseIP("127.0.0.1")
	if name := cameraDescriptionName(server.URL+"/dd.xml", ip); name != "lido" {
		t.Fatalf("got %q", name)
	}
	if name := cameraDescriptionName(server.URL, net.ParseIP("192.0.2.1")); name != "" {
		t.Fatal("must reject another host")
	}
	if requests != 1 {
		t.Fatal("must not request a different host")
	}
}

func TestDiscoveryRejectsRedirectsOversizedAndMalformedDescriptions(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/redirect":
			http.Redirect(w, r, "/unexpected", http.StatusFound)
		case "/unexpected":
			t.Error("must not follow redirect")
		case "/large":
			w.Write([]byte(strings.Repeat("x", 64*1024+1)))
		case "/other":
			w.Write([]byte(`<root><device><friendlyName>lido</friendlyName><manufacturer>Other</manufacturer></device></root>`))
		default:
			w.Write([]byte(`<invalid`))
		}
	}))
	defer server.Close()
	for _, path := range []string{"/redirect", "/large", "/other", "/invalid"} {
		if name := cameraDescriptionName(server.URL+path, net.ParseIP("127.0.0.1")); name != "" {
			t.Errorf("%s returned %q", path, name)
		}
	}
}

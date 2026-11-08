package mobile

import (
	"bufio"
	"bytes"
	"encoding/json"
	"encoding/xml"
	"errors"
	"io"
	"net"
	"net/http"
	"net/url"
	"strings"
	"time"
)

// DiscoverHost sends a unicast probe to the user-selected camera address.
// It needs no iOS multicast entitlement. Response names are not
// treated as authentication; only the subsequent SSH/PTP handshake can do that.
func DiscoverHost(host string) (string, error) {
	if strings.TrimSpace(host) == "" {
		return "", errors.New("请填写相机 IP")
	}
	target, err := net.ResolveUDPAddr("udp4", net.JoinHostPort(strings.TrimSpace(host), "1900"))
	if err != nil {
		return "", err
	}
	if target.IP == nil || target.IP.IsMulticast() || target.IP.IsUnspecified() {
		return "", errors.New("请填写具体的相机 IPv4 地址")
	}
	socket, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4zero, Port: 0})
	if err != nil {
		return "", err
	}
	defer socket.Close()
	socket.SetDeadline(time.Now().Add(4 * time.Second))
	request := "M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 2\r\nST: urn:schemas-sony-com:service:DigitalImaging:1\r\n\r\n"
	_, err = socket.WriteToUDP([]byte(request), target)
	if err != nil {
		return "", err
	}
	type device struct {
		Host string `json:"host"`
		Name string `json:"name"`
	}
	found := []device{}
	seen := map[string]bool{}
	buffer := make([]byte, 8192)
	for {
		n, remote, e := socket.ReadFromUDP(buffer)
		if e != nil {
			break
		}
		if !remote.IP.Equal(target.IP) {
			continue
		}
		response, e := http.ReadResponse(bufio.NewReader(bytes.NewReader(buffer[:n])), nil)
		if e != nil {
			continue
		}
		response.Body.Close()
		service := strings.ToLower(response.Header.Get("ST"))
		if response.StatusCode != http.StatusOK || !strings.HasPrefix(service, "urn:schemas-sony-com:service:") {
			continue
		}
		host := remote.IP.String()
		if !seen[host] {
			name := cameraDescriptionName(response.Header.Get("Location"), target.IP)
			if name == "" {
				name = "Sony 相机 · " + host
			}
			found = append(found, device{host, name})
			seen[host] = true
		}
		if len(found) >= 32 {
			break
		}
	}
	b, err := json.Marshal(found)
	return string(b), err
}

// Fetch only the selected camera's own description. Do not follow a discovery
// response to another host, a redirect, a proxy, or an unbounded XML document.
func cameraDescriptionName(location string, cameraIP net.IP) string {
	u, err := url.Parse(location)
	if err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.User != nil || !net.ParseIP(u.Hostname()).Equal(cameraIP) {
		return ""
	}
	transport := &http.Transport{Proxy: nil, DialContext: (&net.Dialer{Timeout: 2 * time.Second}).DialContext}
	defer transport.CloseIdleConnections()
	client := &http.Client{Timeout: 2 * time.Second, Transport: transport, CheckRedirect: func(_ *http.Request, _ []*http.Request) error { return http.ErrUseLastResponse }}
	response, err := client.Get(u.String())
	if err != nil {
		return ""
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		return ""
	}
	data, err := io.ReadAll(io.LimitReader(response.Body, 64*1024+1))
	if err != nil || len(data) > 64*1024 {
		return ""
	}
	var description struct {
		Device struct {
			Name         string `xml:"friendlyName"`
			Manufacturer string `xml:"manufacturer"`
		} `xml:"device"`
	}
	if xml.Unmarshal(data, &description) != nil {
		return ""
	}
	if maker := strings.ToLower(description.Device.Manufacturer); maker != "" && !strings.Contains(maker, "sony") {
		return ""
	}
	name := strings.TrimSpace(description.Device.Name)
	if len(name) > 256 || strings.IndexFunc(name, func(r rune) bool { return r < 0x20 || r == 0x7f }) >= 0 {
		return ""
	}
	return name
}

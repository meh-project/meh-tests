// Bounded loopback-only Go TLS, X.509 and HTTP/2 interoperability peers.
package main

import (
	"context"
	"crypto/rand"
	"crypto/rsa"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"errors"
	"fmt"
	"io"
	"math/big"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

type goPeerSuite struct {
	ctx                 context.Context
	dir, compiler, root string
	cert                tls.Certificate
	certDER, keyDER     string
	h2Client, mehServer string
}

func main() {
	if len(os.Args) != 3 {
		fmt.Fprintln(os.Stderr, "usage: sec3-go-http2-fixture ROOT COMPILER")
		os.Exit(2)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
	defer cancel()
	if err := runGoPeerSuite(ctx, os.Args[1], os.Args[2]); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}

func runGoPeerSuite(ctx context.Context, root, compiler string) (result error) {
	dir, err := os.MkdirTemp("", "meh-sec3-go-h2-")
	if err != nil {
		return err
	}
	defer func() {
		if result != nil {
			fmt.Fprintln(os.Stderr, "Go HTTP/2 diagnostics retained:", dir)
			return
		}
		result = os.RemoveAll(dir)
	}()
	s := goPeerSuite{ctx: ctx, dir: dir, root: root, compiler: compiler,
		h2Client: filepath.Join(dir, "h2-client"), mehServer: filepath.Join(dir, "meh-server"),
		certDER: filepath.Join(dir, "cert.der"), keyDER: filepath.Join(dir, "key.der")}
	if err := s.makeCertificate(); err != nil {
		return err
	}
	if err := s.build(); err != nil {
		return err
	}
	if err := s.mehToGoTLS(); err != nil {
		return err
	}
	return s.goToMeh()
}

func (s *goPeerSuite) makeCertificate() error {
	key, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		return err
	}
	template := &x509.Certificate{
		SerialNumber: big.NewInt(1), Subject: pkix.Name{CommonName: "localhost"}, DNSNames: []string{"localhost"},
		IPAddresses: []net.IP{net.IPv4(127, 0, 0, 1)}, NotBefore: time.Now().Add(-time.Hour), NotAfter: time.Now().Add(time.Hour),
		IsCA: true, BasicConstraintsValid: true, KeyUsage: x509.KeyUsageCertSign | x509.KeyUsageDigitalSignature,
		ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
	}
	der, err := x509.CreateCertificate(rand.Reader, template, template, &key.PublicKey, key)
	if err != nil {
		return err
	}
	keyDER, err := x509.MarshalPKCS8PrivateKey(key)
	if err != nil {
		return err
	}
	if err := os.WriteFile(s.certDER, der, 0600); err != nil {
		return err
	}
	if err := os.WriteFile(s.keyDER, keyDER, 0600); err != nil {
		return err
	}
	s.cert = tls.Certificate{Certificate: [][]byte{der}, PrivateKey: key}
	return nil
}

func (s *goPeerSuite) build() error {
	compilerRoot := os.Getenv("MEH_COMPILER_ROOT")
	if compilerRoot == "" {
		compilerRoot = filepath.Join(s.root, "../meh")
	}
	args := append([]string{"--stdlib", filepath.Join(compilerRoot, "stdlib")}, strings.Fields(os.Getenv("MEH_TEST_RUNTIME_ARGS"))...)
	if err := s.run("build-h2-client", 5*time.Minute, s.compiler,
		append([]string{"build", filepath.Join(s.root, "toolchain/tls_client_fixture.meh"), "-o", s.h2Client, "--force"}, args...),
		[]string{"MEH_CACHE_DIR=" + filepath.Join(s.dir, "cache")}); err != nil {
		return err
	}
	return s.run("build-meh-server", 5*time.Minute, s.compiler,
		append([]string{"build", filepath.Join(s.root, "toolchain/tls_http_server_fixture.meh"), "-o", s.mehServer, "--force"}, args...),
		[]string{"MEH_CACHE_DIR=" + filepath.Join(s.dir, "cache")})
}

func (s *goPeerSuite) run(label string, limit time.Duration, name string, args, env []string) error {
	ctx, cancel := context.WithTimeout(s.ctx, limit)
	defer cancel()
	cmd := exec.CommandContext(ctx, name, args...)
	cmd.Env = append(os.Environ(), append([]string{"MEHPROCS=1"}, env...)...)
	logPath := filepath.Join(s.dir, label+".log")
	log, err := os.Create(logPath)
	if err != nil {
		return err
	}
	cmd.Stdout, cmd.Stderr = log, log
	err = cmd.Run()
	closeErr := log.Close()
	if err != nil {
		data, _ := os.ReadFile(logPath)
		return fmt.Errorf("%s: %w (deadline: %v)\n%s", label, err, ctx.Err(), data)
	}
	return closeErr
}

func (s *goPeerSuite) mehToGoTLS() error {
	rawListener, err := net.ListenTCP("tcp4", &net.TCPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if err != nil {
		return err
	}
	listener := tls.NewListener(rawListener, &tls.Config{Certificates: []tls.Certificate{s.cert}, NextProtos: []string{"h2"}, MinVersion: tls.VersionTLS13})
	defer listener.Close()
	peerDone := make(chan error, 1)
	go func() {
		conn, err := listener.Accept()
		if err != nil {
			peerDone <- err
			return
		}
		defer conn.Close()
		secure := conn.(*tls.Conn)
		if err := secure.HandshakeContext(s.ctx); err != nil {
			peerDone <- err
			return
		}
		state := secure.ConnectionState()
		if !state.HandshakeComplete || state.NegotiatedProtocol != "h2" {
			peerDone <- fmt.Errorf("Go TLS peer negotiated %q", state.NegotiatedProtocol)
			return
		}
		peerDone <- nil
	}()
	port := listener.Addr().(*net.TCPAddr).Port
	if err := s.run("meh-to-go", 20*time.Second, s.h2Client, nil, []string{
		"MEH_TLS_CA_DER=" + s.certDER, "MEH_TLS_HOST=localhost", "MEH_TLS_SERVER_PORT=" + strconv.Itoa(port), "MEH_TLS_ALPN=h2",
	}); err != nil {
		return err
	}
	select {
	case err := <-peerDone:
		if err != nil {
			return err
		}
	case <-time.After(3 * time.Second):
		return fmt.Errorf("Go TLS peer did not observe Meh handshake")
	}
	fmt.Println("pass: Meh client -> Go standard-library TLS/X.509 ALPN peer")
	return nil
}

func (s *goPeerSuite) goToMeh() error {
	var err error
	for attempt := 1; attempt <= 3; attempt++ {
		if err = s.goToMehOnce(); err == nil {
			return nil
		}
		if !errors.Is(err, io.EOF) && !errors.Is(err, io.ErrUnexpectedEOF) {
			return err
		}
	}
	return fmt.Errorf("Go HTTP/2 peer failed after retries: %w", err)
}

func (s *goPeerSuite) goToMehOnce() error {
	portListener, err := net.ListenTCP("tcp4", &net.TCPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if err != nil {
		return err
	}
	port := portListener.Addr().(*net.TCPAddr).Port
	portListener.Close()
	ready := filepath.Join(s.dir, "meh.ready")
	if err := os.Remove(ready); err != nil && !os.IsNotExist(err) {
		return err
	}
	ctx, cancel := context.WithTimeout(s.ctx, 20*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, s.mehServer)
	cmd.Env = append(os.Environ(), "MEHPROCS=1", "MEH_TLS_CERT_DER="+s.certDER, "MEH_TLS_KEY_DER="+s.keyDER,
		"MEH_TLS_SERVER_PORT="+strconv.Itoa(port), "MEH_TLS_READY_FILE="+ready, "MEH_TLS_ALPN=h2", "MEH_TLS_TIMEOUT=20")
	log, err := os.Create(filepath.Join(s.dir, "meh-server.log"))
	if err != nil {
		return err
	}
	cmd.Stdout, cmd.Stderr = log, log
	if err := cmd.Start(); err != nil {
		log.Close()
		return err
	}
	defer func() { _ = cmd.Process.Kill(); _ = cmd.Wait(); _ = log.Close() }()
	for deadline := time.Now().Add(5 * time.Second); time.Now().Before(deadline); time.Sleep(20 * time.Millisecond) {
		if data, err := os.ReadFile(ready); err == nil && strings.TrimSpace(string(data)) == strconv.Itoa(port) {
			break
		}
	}
	if data, err := os.ReadFile(ready); err != nil || strings.TrimSpace(string(data)) != strconv.Itoa(port) {
		return fmt.Errorf("Meh HTTP/2 server did not become ready")
	}
	roots := x509.NewCertPool()
	leaf, err := x509.ParseCertificate(s.cert.Certificate[0])
	if err != nil {
		return err
	}
	roots.AddCert(leaf)
	client := &http.Client{Timeout: 10 * time.Second, Transport: &http.Transport{DisableCompression: true, ForceAttemptHTTP2: true, TLSClientConfig: &tls.Config{RootCAs: roots, ServerName: "localhost", MinVersion: tls.VersionTLS13, CurvePreferences: []tls.CurveID{tls.X25519}}}}
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, "https://localhost:"+strconv.Itoa(port)+"/", nil)
	if err != nil {
		return err
	}
	// Do not add Go's default User-Agent or Accept-Encoding fields: this keeps
	// the controlled peer in the negotiated zero-dynamic-HPACK profile.
	request.Header.Set("User-Agent", "")
	response, err := client.Do(request)
	if err != nil {
		return err
	}
	body, readErr := io.ReadAll(response.Body)
	closeErr := response.Body.Close()
	if readErr != nil {
		return readErr
	}
	if closeErr != nil {
		return closeErr
	}
	if response.ProtoMajor != 2 || response.StatusCode != http.StatusOK || string(body) != "tls http ok" {
		return fmt.Errorf("unexpected Meh HTTP/2 response: %s %q", response.Proto, body)
	}
	// ServeTLS deliberately remains available for another connection. The peer
	// has completed its one bounded request, so terminate that test process.
	_ = cmd.Process.Kill()
	_ = cmd.Wait()
	fmt.Println("pass: Go standard-library HTTP/2 client -> Meh server")
	return nil
}

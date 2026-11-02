// Bounded certificate integration peers for Linux and macOS.
package main

import (
	"context"
	"crypto/rand"
	"crypto/rsa"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"fmt"
	"math/big"
	"net"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"time"
)

type certificateSuite struct {
	ctx                       context.Context
	dir, fixture, ca, otherCA string
	certificate               tls.Certificate
}

func main() {
	ctx, cancel := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer cancel()
	if len(os.Args) != 3 {
		fmt.Fprintln(os.Stderr, "usage: certificate-fixture ROOT COMPILER")
		os.Exit(2)
	}
	if err := runCertificateSuite(ctx, os.Args[1], os.Args[2]); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}

func runCertificateSuite(ctx context.Context, root, compiler string) (result error) {
	dir, err := os.MkdirTemp("", "meh-certificates-")
	if err != nil {
		return err
	}
	defer func() {
		if result != nil {
			fmt.Fprintln(os.Stderr, "certificate diagnostics retained:", dir)
		} else {
			result = os.RemoveAll(dir)
		}
	}()
	s := certificateSuite{ctx: ctx, dir: dir, fixture: filepath.Join(dir, "certificate-test")}
	compilerRoot := os.Getenv("MEH_COMPILER_ROOT")
	if compilerRoot == "" {
		compilerRoot = filepath.Join(root, "../meh")
	}
	args := []string{"build", "--stdlib", filepath.Join(compilerRoot, "stdlib"), filepath.Join(root, "security/certificates/main.meh"), "-o", s.fixture, "--force"}
	args = append(args, strings.Fields(os.Getenv("MEH_TEST_RUNTIME_ARGS"))...)
	env := []string{"MEH_CACHE_DIR=" + filepath.Join(dir, "cache")}
	if err := s.run("build", 10*time.Minute, compiler, args, env); err != nil {
		return err
	}
	if err := s.makeCertificates(); err != nil {
		return err
	}
	for _, version := range []uint16{tls.VersionTLS12, tls.VersionTLS13} {
		for _, kind := range []string{"trusted", "untrusted", "hostname"} {
			if err := s.localCase(version, kind); err != nil {
				return err
			}
		}
	}
	for _, kind := range []string{"disconnect", "stall"} {
		if err := s.localCase(tls.VersionTLS13, kind); err != nil {
			return err
		}
	}
	if err := s.mehServer(); err != nil {
		return err
	}
	host := os.Getenv("MEH_TLS_TEST_HOST")
	if host == "" {
		host = "grimdork.net"
	}
	return s.run("live-"+host, 15*time.Second, s.fixture, nil,
		[]string{"MEH_CERT_MODE=live", "MEH_CERT_HOST=" + host, "MEH_CERT_PORT=443"})
}

// Commands own a process group. Cancellation signals the group; WaitDelay
// bounds the direct child's exit. After Wait, kill any remaining descendants.
func (s *certificateSuite) command(ctx context.Context, name string, args, env []string) *exec.Cmd {
	cmd := exec.CommandContext(ctx, name, args...)
	cmd.Env = append(os.Environ(), append([]string{"MEHPROCS=1"}, env...)...)
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	cmd.Cancel = func() error { return syscall.Kill(-cmd.Process.Pid, syscall.SIGTERM) }
	cmd.WaitDelay = 2 * time.Second
	return cmd
}

func (s *certificateSuite) run(label string, bound time.Duration, name string, args, env []string) error {
	fmt.Println("start:", label)
	ctx, cancel := context.WithTimeout(s.ctx, bound)
	defer cancel()
	cmd := s.command(ctx, name, args, env)
	path := filepath.Join(s.dir, label+".log")
	log, err := os.Create(path)
	if err != nil {
		return err
	}
	cmd.Stdout, cmd.Stderr = log, log
	err = cmd.Run()
	if cmd.Process != nil {
		_ = syscall.Kill(-cmd.Process.Pid, syscall.SIGKILL)
	}
	closeErr := log.Close()
	if err != nil {
		output, _ := os.ReadFile(path)
		return fmt.Errorf("%s: %w (deadline: %v)\n%s", label, err, ctx.Err(), output)
	}
	if closeErr != nil {
		return closeErr
	}
	fmt.Println("pass:", label)
	return nil
}

func (s *certificateSuite) makeCertificates() error {
	for i, name := range []string{"trusted", "other"} {
		key, err := rsa.GenerateKey(rand.Reader, 2048)
		if err != nil {
			return err
		}
		template := &x509.Certificate{
			SerialNumber: big.NewInt(int64(i + 1)), Subject: pkix.Name{CommonName: name},
			DNSNames: []string{"localhost"}, NotBefore: time.Now().Add(-time.Hour), NotAfter: time.Now().Add(24 * time.Hour),
			IsCA: true, BasicConstraintsValid: true,
			KeyUsage:    x509.KeyUsageCertSign | x509.KeyUsageDigitalSignature,
			ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		}
		der, err := x509.CreateCertificate(rand.Reader, template, template, &key.PublicKey, key)
		if err != nil {
			return err
		}
		path := filepath.Join(s.dir, name+".der")
		if err := os.WriteFile(path, der, 0600); err != nil {
			return err
		}
		if i != 0 {
			s.otherCA = path
			continue
		}
		s.ca = path
		s.certificate = tls.Certificate{Certificate: [][]byte{der}, PrivateKey: key}
		privateDER, err := x509.MarshalPKCS8PrivateKey(key)
		if err != nil {
			return err
		}
		if err := os.WriteFile(filepath.Join(s.dir, "key.der"), privateDER, 0600); err != nil {
			return err
		}
	}
	return nil
}

func (s *certificateSuite) localCase(version uint16, kind string) error {
	listener, err := net.ListenTCP("tcp4", &net.TCPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if err != nil {
		return err
	}
	if err := listener.SetDeadline(time.Now().Add(15 * time.Second)); err != nil {
		listener.Close()
		return err
	}
	peerDone := make(chan error, 1)
	stop := make(chan struct{})
	go func() {
		conn, err := listener.AcceptTCP()
		if err != nil {
			peerDone <- err
			return
		}
		defer conn.Close()
		if err := conn.SetDeadline(time.Now().Add(12 * time.Second)); err != nil {
			peerDone <- err
			return
		}
		if kind == "disconnect" {
			peerDone <- nil
			return
		}
		if kind == "stall" {
			<-stop
			peerDone <- nil
			return
		}
		peer := tls.Server(conn, &tls.Config{Certificates: []tls.Certificate{s.certificate}, MinVersion: version, MaxVersion: version})
		err = peer.HandshakeContext(s.ctx)
		if kind != "trusted" {
			err = nil
		}
		peerDone <- err
	}()
	// Always join the peer, including when the client fails before connecting.
	defer func() { close(stop); listener.Close(); <-peerDone }()
	ca, host, expected := s.ca, "localhost", ""
	if kind == "untrusted" {
		ca = s.otherCA
		expected = "tls: server certificate is not trusted"
	}
	if kind == "hostname" {
		host = "wrong.invalid"
		expected = "tls: certificate hostname does not match " + host
	}
	transportFailure := kind == "disconnect" || kind == "stall"
	if transportFailure {
		expected = "tls: server certificate is not trusted"
	}
	label := fmt.Sprintf("TLS%d-%s", version, kind)
	err = s.run(label, 15*time.Second, s.fixture, nil, []string{
		"MEH_CERT_MODE=local", "MEH_CA_FILE=" + ca, "MEH_CERT_HOST=" + host,
		"MEH_CERT_PORT=" + strconv.Itoa(listener.Addr().(*net.TCPAddr).Port), "MEH_CERT_ERROR=" + expected,
	})
	if transportFailure {
		if err == nil {
			return fmt.Errorf("%s incorrectly passed a transport failure", kind)
		}
		if !strings.Contains(err.Error(), "wrong rejection:") {
			return err
		}
		fmt.Println("pass: transport failure is not certificate rejection:", kind)
		return nil
	}
	if err != nil {
		return err
	}
	// Leave the value available for the deferred join.
	peerErr := <-peerDone
	peerDone <- peerErr
	return peerErr
}

func (s *certificateSuite) mehServer() error {
	var err error
	for attempt := 0; attempt < 3; attempt++ {
		err = s.mehServerOnce()
		if err == nil {
			return nil
		}
	}
	return err
}

func (s *certificateSuite) mehServerOnce() error {
	ctx, cancel := context.WithTimeout(s.ctx, 45*time.Second)
	defer cancel()
	cmd := s.command(ctx, s.fixture, nil, []string{"MEH_CERT_MODE=server", "MEH_CERT_FILE=" + s.ca, "MEH_KEY_FILE=" + filepath.Join(s.dir, "key.der")})
	path := filepath.Join(s.dir, "meh-server.log")
	log, err := os.Create(path)
	if err != nil {
		return err
	}
	defer log.Close()
	cmd.Stdout, cmd.Stderr = log, log
	if err := cmd.Start(); err != nil {
		return err
	}
	done := make(chan error, 1)
	go func() { done <- cmd.Wait() }()
	defer func() { cancel(); _ = syscall.Kill(-cmd.Process.Pid, syscall.SIGKILL); <-done }()
	var port int
	deadline := time.Now().Add(15 * time.Second)
	for port == 0 && time.Now().Before(deadline) {
		data, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		for _, line := range strings.Split(string(data), "\n") {
			if strings.HasPrefix(line, "ready: ") {
				port, _ = strconv.Atoi(strings.TrimPrefix(line, "ready: "))
			}
		}
		select {
		case err := <-done:
			done <- err
			return fmt.Errorf("Meh server exited before handshake: %v\n%s", err, data)
		case <-time.After(20 * time.Millisecond):
		}
	}
	if port == 0 {
		data, _ := os.ReadFile(path)
		return fmt.Errorf("Meh server readiness timed out\n%s", data)
	}
	roots := x509.NewCertPool()
	cert, err := x509.ParseCertificate(s.certificate.Certificate[0])
	if err != nil {
		return err
	}
	roots.AddCert(cert)
	dialer := tls.Dialer{NetDialer: &net.Dialer{Timeout: 20 * time.Second}, Config: &tls.Config{RootCAs: roots, ServerName: "localhost", MinVersion: tls.VersionTLS13, CurvePreferences: []tls.CurveID{tls.X25519}}}
	conn, err := dialer.DialContext(ctx, "tcp4", net.JoinHostPort("127.0.0.1", strconv.Itoa(port)))
	if err != nil {
		data, _ := os.ReadFile(path)
		return fmt.Errorf("Meh server handshake: %w\n%s", err, data)
	}
	defer conn.Close()
	err = <-done
	done <- err
	if err != nil {
		data, _ := os.ReadFile(path)
		return fmt.Errorf("Meh server shutdown: %w\n%s", err, data)
	}
	fmt.Println("pass: Meh server credentials, handshake and shutdown")
	return nil
}

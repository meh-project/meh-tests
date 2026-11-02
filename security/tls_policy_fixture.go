// Bounded, loopback-only peers for the TLS policy regression script.
package main

import (
	"encoding/binary"
	"fmt"
	"io"
	"net"
	"os"
	"strconv"
	"time"
)

func main() {
	if len(os.Args) != 3 {
		fatal(fmt.Errorf("usage: tls-policy-fixture mode port"))
	}
	port, err := strconv.Atoi(os.Args[2])
	if err != nil || port < 1024 || port > 65535 {
		fatal(fmt.Errorf("invalid loopback port"))
	}
	address := net.JoinHostPort("127.0.0.1", strconv.Itoa(port))
	if os.Args[1] == "idle" || os.Args[1] == "trickle" {
		err = stalledPeer(address, os.Args[1] == "trickle")
	} else {
		err = rejectingPeer(address, os.Args[1])
	}
	if err != nil {
		fatal(err)
	}
}

func fatal(err error) {
	fmt.Fprintln(os.Stderr, err)
	os.Exit(1)
}

func stalledPeer(address string, trickle bool) error {
	conn, err := net.DialTimeout("tcp4", address, 3*time.Second)
	if err != nil {
		return err
	}
	defer conn.Close()
	limit := 33 * time.Second
	if trickle {
		limit = 2500 * time.Millisecond
	}
	started := time.Now()
	if err := conn.SetDeadline(started.Add(limit)); err != nil {
		return err
	}
	if trickle {
		// A plausible record header, dripped slowly enough to outlive a
		// one-second deadline while keeping every individual read active.
		for _, b := range []byte{22, 3, 3, 0, 100, 1, 0, 0, 96} {
			if _, err := conn.Write([]byte{b}); err != nil {
				break
			}
			time.Sleep(200 * time.Millisecond)
		}
	}
	var b [1]byte
	_, err = conn.Read(b[:])
	if timeout, ok := err.(net.Error); ok && timeout.Timeout() {
		return fmt.Errorf("peer held handshake beyond %s", limit)
	}
	if err == nil {
		return fmt.Errorf("stalled peer unexpectedly received application data")
	}
	if !trickle && time.Since(started) < 28*time.Second {
		return fmt.Errorf("default handshake failed before its deadline: %s", time.Since(started))
	}
	return nil
}

func rejectingPeer(address, mode string) error {
	listener, err := net.ListenTCP("tcp4", mustAddress(address))
	if err != nil {
		return err
	}
	defer listener.Close()
	if err := listener.SetDeadline(time.Now().Add(8 * time.Second)); err != nil {
		return err
	}
	fmt.Println("ready")
	conn, err := listener.AcceptTCP()
	if err != nil {
		return err
	}
	defer conn.Close()
	if err := conn.SetDeadline(time.Now().Add(5 * time.Second)); err != nil {
		return err
	}
	var header [5]byte
	if _, err := io.ReadFull(conn, header[:]); err != nil {
		return err
	}
	length := int(binary.BigEndian.Uint16(header[3:]))
	if header[0] != 22 || length > 16384 {
		return fmt.Errorf("invalid ClientHello record")
	}
	if _, err := io.CopyN(io.Discard, conn, int64(length)); err != nil {
		return err
	}
	var record []byte
	switch mode {
	case "alert", "version-alert":
		alert := byte(40)
		if mode == "version-alert" {
			alert = 70
		}
		record = []byte{21, 3, 3, 0, 2, 2, alert}
	case "sentinel0", "sentinel1", "bad-keyshare":
		body := make([]byte, 38)
		body[0], body[1] = 3, 3
		body[35], body[36] = 0xc0, 0x2f
		if mode == "bad-keyshare" {
			body[35], body[36] = 0x13, 1
			body = append(body, 0, 10, 0, 43, 0, 2, 3, 4, 0, 51, 0, 0)
		} else {
			copy(body[26:33], "DOWNGRD")
			if mode == "sentinel1" {
				body[33] = 1
			}
		}
		handshake := append([]byte{2, 0, 0, byte(len(body))}, body...)
		record = append([]byte{22, 3, 3, 0, byte(len(handshake))}, handshake...)
	default:
		return fmt.Errorf("unknown rejection mode %q", mode)
	}
	if _, err := conn.Write(record); err != nil {
		return err
	}
	if err := conn.Close(); err != nil {
		return err
	}
	if err := listener.SetDeadline(time.Now().Add(750 * time.Millisecond)); err != nil {
		return err
	}
	second, err := listener.AcceptTCP()
	if err == nil {
		second.Close()
		return fmt.Errorf("client silently opened a fallback connection")
	}
	if timeout, ok := err.(net.Error); !ok || !timeout.Timeout() {
		return err
	}
	fmt.Println("rejected without reconnect")
	return nil
}

func mustAddress(address string) *net.TCPAddr {
	addr, err := net.ResolveTCPAddr("tcp4", address)
	if err != nil {
		fatal(err)
	}
	return addr
}

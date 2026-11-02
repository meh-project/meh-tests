package main

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"testing"
	"time"
)

func TestCertificateChildFailures(t *testing.T) {
	for _, tc := range []struct {
		name, script string
		bound        time.Duration
	}{
		{"exit", "echo $$; exit 7", time.Second},
		{"terminated", "echo $$; kill -TERM $$", time.Second},
		{"timeout", "trap '' TERM; echo $$; while :; do :; done", 200 * time.Millisecond},
	} {
		t.Run(tc.name, func(t *testing.T) {
			s := certificateSuite{ctx: context.Background(), dir: t.TempDir()}
			start := time.Now()
			if err := s.run(tc.name, tc.bound, "/bin/sh", []string{"-c", tc.script}, nil); err == nil {
				t.Fatal("failed child counted as a pass")
			}
			if time.Since(start) > 5*time.Second {
				t.Fatal("child cleanup exceeded bound")
			}
			data, err := os.ReadFile(filepath.Join(s.dir, tc.name+".log"))
			if err != nil {
				t.Fatal(err)
			}
			pid, err := strconv.Atoi(strings.TrimSpace(string(data)))
			if err != nil || pid <= 0 {
				t.Fatalf("missing child PID: %q", data)
			}
			if err := syscall.Kill(pid, 0); !errors.Is(err, syscall.ESRCH) {
				t.Fatalf("child %d was not reaped: %v", pid, err)
			}
		})
	}
}

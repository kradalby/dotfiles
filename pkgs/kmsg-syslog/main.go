//go:build linux

// Command kmsg-syslog sends the kernel log to a syslog receiver over UDP. It
// runs from RAM and touches no disk, so it still works when the disk that
// journald writes to is gone.
package main

import (
	"fmt"
	"log/slog"
	"net"
	"os"
	"os/signal"
	"syscall"
)

func run() error {
	addr := os.Getenv("KMSG_SYSLOG_ADDR")

	out, err := net.Dial("udp", addr)
	if err != nil {
		return fmt.Errorf("KMSG_SYSLOG_ADDR %q: %w", addr, err)
	}

	kmsg, err := os.Open("/dev/kmsg")
	if err != nil {
		return err
	}

	// Without this the kernel can drop our code from memory, and reading it back
	// needs the disk.
	if err := syscall.Mlockall(syscall.MCL_CURRENT | syscall.MCL_FUTURE); err != nil {
		return fmt.Errorf("locking memory: %w", err)
	}

	slog.Info("forwarding kernel log", "to", addr)

	return forward(kmsg, out)
}

func main() {
	// As PID 1 of a container no signal stops us by default. LXC sends SIGPWR, or
	// SIGRTMIN+3 to an init that blocks it. Go keeps the mask it starts with, and
	// LXC starts us with that signal blocked.
	const sigrtmin3 = syscall.Signal(34 + 3)
	stop := make(chan os.Signal, 1)
	signal.Notify(stop, syscall.SIGPWR, sigrtmin3, syscall.SIGTERM)
	go func() {
		<-stop
		os.Exit(0)
	}()

	slog.Error("stopped", "err", run())
	os.Exit(1)
}

package main

import (
	"errors"
	"io"
	"os"
	"slices"
	"syscall"
	"testing"
)

type step struct {
	record string
	err    error
}

type fakeKmsg []step

func (k *fakeKmsg) Read(p []byte) (int, error) {
	if len(*k) == 0 {
		return 0, io.EOF
	}
	s := (*k)[0]
	*k = (*k)[1:]
	return copy(p, s.record), s.err
}

type flakyNet struct{ sent []string }

func (n *flakyNet) Write(p []byte) (int, error) {
	n.sent = append(n.sent, string(p))
	if len(n.sent) == 1 {
		return 0, syscall.ENETUNREACH
	}
	return len(p), nil
}

func TestForwardSurvivesOverrunAndNetworkErrors(t *testing.T) {
	overrun := &os.PathError{Op: "read", Path: "/dev/kmsg", Err: syscall.EPIPE}
	kmsg := &fakeKmsg{{record: "6,1,1000000,-;one"}, {err: overrun}, {record: "6,2,2000000,-;two"}}
	out := &flakyNet{}

	if err := forward(kmsg, out); !errors.Is(err, io.EOF) {
		t.Fatalf("forward() = %v, want EOF", err)
	}
	if want := []string{"<6>1 - - kernel - - - [    1.000000] one", "<6>1 - - kernel - - - [    2.000000] two"}; !slices.Equal(out.sent, want) {
		t.Fatalf("sent %q, want %q", out.sent, want)
	}
}

func TestSyslogMessage(t *testing.T) {
	for record, want := range map[string]string{
		"3,812,345678901,-;nvme nvme0: I/O timeout; aborting\n SUBSYSTEM=nvme\n DEVICE=c241:0\n": "<3>1 - - kernel - - - [  345.678901] nvme nvme0: I/O timeout; aborting",
		"30,7,5000042,c,caller=T1;from userspace\n":                                              "<30>1 - - kernel - - - [    5.000042] from userspace",
		"not a record": "<5>1 - - kernel - - - not a record",
		"999,1,1,-;x":  "<5>1 - - kernel - - - 999,1,1,-;x",
	} {
		if got := string(syslogMessage([]byte(record))); got != want {
			t.Errorf("syslogMessage(%q) = %q, want %q", record, got, want)
		}
	}
}

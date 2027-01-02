package main

import (
	"bytes"
	"errors"
	"fmt"
	"io"
	"strconv"
	"syscall"
)

// Larger than any record /dev/kmsg returns; a short buffer is an error there.
const recordSize = 16 << 10

// forward sends each kernel record as one datagram. A read returns one record.
func forward(kmsg io.Reader, out io.Writer) error {
	buf := make([]byte, recordSize)
	for {
		n, err := kmsg.Read(buf)
		if errors.Is(err, syscall.EPIPE) {
			// The kernel overwrote records before we read them. The next read
			// continues at the oldest one left.
			continue
		}
		if err != nil {
			return fmt.Errorf("reading kernel log: %w", err)
		}

		// Nowhere to report a lost datagram, and the next one may get through.
		_, _ = out.Write(syslogMessage(buf[:n]))
	}
}

// syslogMessage turns a record, "priority,sequence,microseconds,flags;text",
// into an RFC 5424 message. The text starts with the time since boot, as dmesg
// prints it: the wall clock is the receiver's to add. A record in another form
// is sent whole.
func syslogMessage(record []byte) []byte {
	// Lines after the first hold device properties.
	line, _, _ := bytes.Cut(record, []byte("\n"))

	prefix, text, _ := bytes.Cut(line, []byte(";"))
	fields := bytes.Split(prefix, []byte(","))
	if len(fields) >= 3 {
		prio, err1 := strconv.ParseUint(string(fields[0]), 10, 8)
		usec, err2 := strconv.ParseUint(string(fields[2]), 10, 64)
		if err1 == nil && err2 == nil && prio <= 191 {
			return fmt.Appendf(nil, "<%d>1 - - kernel - - - [%5d.%06d] %s", prio, usec/1e6, usec%1e6, text)
		}
	}

	return fmt.Appendf(nil, "<5>1 - - kernel - - - %s", line)
}

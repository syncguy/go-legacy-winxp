// Copyright 2014 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

package sysrand

import (
	"bytes"
	"errors"
	"testing"
)

func TestBatched(t *testing.T) {
	fillBatched := batched(func(p []byte) error {
		for i := range p {
			p[i] = byte(i)
		}
		return nil
	}, 5)

	p := make([]byte, 13)
	if err := fillBatched(p); err != nil {
		t.Fatalf("batched function returned error: %s", err)
	}
	expected := []byte{0, 1, 2, 3, 4, 0, 1, 2, 3, 4, 0, 1, 2}
	if !bytes.Equal(expected, p) {
		t.Errorf("incorrect batch result: got %x, want %x", p, expected)
	}
}

func TestBatchedStopsOnError(t *testing.T) {
	wantErr := errors.New("synthetic RNG failure")
	p := bytes.Repeat([]byte{0xA5}, 13)
	calls := 0
	fillBatched := batched(func(b []byte) error {
		calls++
		if calls == 2 {
			return wantErr
		}
		for i := range b {
			b[i] = 0x5A
		}
		return nil
	}, 5)
	if err := fillBatched(p); !errors.Is(err, wantErr) {
		t.Fatalf("got error %v, want %v", err, wantErr)
	}
	if calls != 2 {
		t.Fatalf("got %d calls, want 2", calls)
	}
	want := append(bytes.Repeat([]byte{0x5A}, 5), bytes.Repeat([]byte{0xA5}, 8)...)
	if !bytes.Equal(p, want) {
		t.Errorf("got %x, want %x (no write after failure)", p, want)
	}
}

package main

import (
	"testing"

	"golang.org/x/sys/windows"
)

func TestRaisePriority(t *testing.T) {
	raisePriority()
	if p, err := windows.GetPriorityClass(windows.CurrentProcess()); err != nil || p != windows.ABOVE_NORMAL_PRIORITY_CLASS {
		t.Fatalf("priority %#x %v", p, err)
	}
}

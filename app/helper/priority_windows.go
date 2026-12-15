package main

import (
	"log"

	"golang.org/x/sys/windows"
)

// raisePriority keeps the stream's packets moving while a game or a build has every core busy. Measured on loopback
// with all cores loaded: 5-50% loss at 60 Mbps at normal priority, about none like this (docs/plan-stability.md).
func raisePriority() {
	if err := windows.SetPriorityClass(windows.CurrentProcess(), windows.ABOVE_NORMAL_PRIORITY_CLASS); err != nil {
		log.Printf("solinear-net: priority unchanged: %v", err)
	}
}

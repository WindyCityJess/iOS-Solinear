//go:build !windows

package main

func raisePriority() {} // a Mac only lets root raise it

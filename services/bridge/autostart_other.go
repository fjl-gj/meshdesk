//go:build desktop && !windows

package main

func getAutoStartEnabled() bool        { return false }
func setAutoStartEnabled(_ bool) error { return nil }
func acquireSingleInstance(_ string) bool { return true }
func startSystemTray(_, _ func())      {}
func stopSystemTray()                  {}

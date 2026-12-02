//go:build desktop && !windows

package main

func getAutoStartEnabled() bool         { return false }
func setAutoStartEnabled(_ bool) error  { return nil }
func startSystemTray(_, _ func())       {}
func stopSystemTray()                   {}

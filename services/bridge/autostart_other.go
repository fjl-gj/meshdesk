//go:build desktop && !windows && !darwin && !linux

package main

func getAutoStartEnabled() bool        { return false }
func setAutoStartEnabled(_ bool) error { return nil }

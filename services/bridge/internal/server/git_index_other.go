//go:build !windows

package server

// On Unix an open file does not prevent atomic replacement by rename.
func reserveIndexReplacement(string) (func(), error) { return nil, nil }

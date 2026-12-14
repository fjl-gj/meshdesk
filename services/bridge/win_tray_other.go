//go:build !(desktop && windows)

package main

func SetTrayPowerWakeHandler(func()) {}

//go:build desktop && windows

package main

import (
	"os"
	"strings"

	"golang.org/x/sys/windows/registry"
)

const runRegPath = `Software\Microsoft\Windows\CurrentVersion\Run`
const runRegName = "MeshDesk"

func getAutoStartEnabled() bool {
	k, err := registry.OpenKey(registry.CURRENT_USER, runRegPath, registry.QUERY_VALUE)
	if err != nil {
		return false
	}
	defer k.Close()
	val, _, err := k.GetStringValue(runRegName)
	return err == nil && strings.TrimSpace(val) != ""
}

func setAutoStartEnabled(enable bool) error {
	k, _, err := registry.CreateKey(registry.CURRENT_USER, runRegPath, registry.SET_VALUE)
	if err != nil {
		return err
	}
	defer k.Close()
	if !enable {
		err = k.DeleteValue(runRegName)
		if err == registry.ErrNotExist {
			return nil
		}
		return err
	}
	exe, err := os.Executable()
	if err != nil {
		return err
	}
	return k.SetStringValue(runRegName, `"`+exe+`"`)
}

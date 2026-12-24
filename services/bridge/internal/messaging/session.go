// Package messaging defines the local session operations shared by chat transports.
// Providers and authorization remain owned by the Bridge server.
package messaging

import "time"

type Session struct {
	Access, Outcome string
	Queue           int
	Pending         bool
	UpdatedAt       time.Time
	ID              string
	ProviderID      string
	ProviderLbl     string
	ProjectName     string
	Workdir         string
	Title           string
	OriginForm      string
	CanChat         bool
	Running         bool
	RunID           string
}

type Backend interface {
	DeviceName() string
	ListSessions() []Session
	ResolveSession(id string) (Session, bool)
	ListProviders() []string
	CreateSession(provider, dir, title string) (Session, error)
	History(Session, int, bool) (string, error)
}

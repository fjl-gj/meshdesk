// Package messaging defines the local session operations shared by chat transports.
// Providers and authorization remain owned by the Bridge server.
package messaging

import (
	"errors"
	"time"
)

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

type Creator interface {
	CreateSession(provider, dir, title string) (Session, error)
}

func NewSession(b Creator, provider, dir, title, origin string) (Session, error) {
	if origin == "" {
		return b.CreateSession(provider, dir, title)
	}
	if scoped, ok := b.(interface {
		CreateSessionWithOrigin(provider, dir, title, origin string) (Session, error)
	}); ok {
		return scoped.CreateSessionWithOrigin(provider, dir, title, origin)
	}
	return Session{}, errors.New("当前服务不支持指定来源，请更新 Studio")
}

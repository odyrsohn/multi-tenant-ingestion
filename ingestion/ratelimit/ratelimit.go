// Package ratelimit implements a per-tenant token-bucket rate limiter.
//
// Buckets are refilled lazily on access (no timer goroutine per tenant) and
// idle tenants are evicted by a single janitor goroutine, keeping memory
// bounded regardless of tenant cardinality.
package ratelimit

import (
	"sync"
	"time"
)

type bucket struct {
	mu       sync.Mutex
	tokens   float64
	lastFill time.Time
	lastSeen time.Time
}

// Limiter is a concurrent token-bucket rate limiter keyed by tenant ID.
type Limiter struct {
	mu       sync.RWMutex
	buckets  map[string]*bucket
	capacity float64
	rate     float64 // tokens per second
	idleTTL  time.Duration
	now      func() time.Time
	done     chan struct{}
}

// New creates a Limiter allowing `rate` requests/second with bursts up to
// `capacity` per tenant. Tenants idle for idleTTL are evicted.
func New(rate float64, capacity int, idleTTL time.Duration) *Limiter {
	l := &Limiter{
		buckets:  make(map[string]*bucket),
		capacity: float64(capacity),
		rate:     rate,
		idleTTL:  idleTTL,
		now:      time.Now,
		done:     make(chan struct{}),
	}
	go l.janitor()
	return l
}

// Allow reports whether the tenant may proceed, consuming one token if so.
func (l *Limiter) Allow(tenantID string) bool {
	l.mu.RLock()
	b, ok := l.buckets[tenantID]
	l.mu.RUnlock()

	if !ok {
		l.mu.Lock()
		if b, ok = l.buckets[tenantID]; !ok {
			b = &bucket{tokens: l.capacity, lastFill: l.now()}
			l.buckets[tenantID] = b
		}
		l.mu.Unlock()
	}

	b.mu.Lock()
	defer b.mu.Unlock()

	now := l.now()
	elapsed := now.Sub(b.lastFill).Seconds()
	if elapsed > 0 {
		b.tokens = min(l.capacity, b.tokens+elapsed*l.rate)
		b.lastFill = now
	}
	b.lastSeen = now

	if b.tokens < 1 {
		return false
	}
	b.tokens--
	return true
}

// Tenants returns the number of tracked tenants (for metrics).
func (l *Limiter) Tenants() int {
	l.mu.RLock()
	defer l.mu.RUnlock()
	return len(l.buckets)
}

// Close stops the janitor goroutine.
func (l *Limiter) Close() { close(l.done) }

func (l *Limiter) janitor() {
	interval := l.idleTTL / 2
	if interval < time.Second {
		interval = time.Second
	}
	ticker := time.NewTicker(interval)
	defer ticker.Stop()
	for {
		select {
		case <-l.done:
			return
		case <-ticker.C:
			l.evictIdle()
		}
	}
}

func (l *Limiter) evictIdle() {
	cutoff := l.now().Add(-l.idleTTL)
	l.mu.Lock()
	defer l.mu.Unlock()
	for id, b := range l.buckets {
		b.mu.Lock()
		idle := b.lastSeen.Before(cutoff)
		b.mu.Unlock()
		if idle {
			delete(l.buckets, id)
		}
	}
}

func min(a, b float64) float64 {
	if a < b {
		return a
	}
	return b
}

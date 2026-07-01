package ratelimit

import (
	"sync"
	"testing"
	"time"
)

func newTestLimiter(rate float64, capacity int) (*Limiter, *time.Time) {
	now := time.Unix(0, 0)
	l := New(rate, capacity, time.Minute)
	l.now = func() time.Time { return now }
	return l, &now
}

func TestBurstThenExhaust(t *testing.T) {
	l, _ := newTestLimiter(1, 3)
	defer l.Close()

	for i := 0; i < 3; i++ {
		if !l.Allow("t1") {
			t.Fatalf("request %d should be allowed within burst", i)
		}
	}
	if l.Allow("t1") {
		t.Fatal("request beyond burst capacity should be denied")
	}
}

func TestRefill(t *testing.T) {
	l, now := newTestLimiter(2, 2) // 2 tokens/sec
	defer l.Close()

	l.Allow("t1")
	l.Allow("t1")
	if l.Allow("t1") {
		t.Fatal("bucket should be empty")
	}

	*now = now.Add(500 * time.Millisecond) // refills 1 token
	if !l.Allow("t1") {
		t.Fatal("expected refill after 500ms at 2 tokens/sec")
	}
	if l.Allow("t1") {
		t.Fatal("only one token should have refilled")
	}
}

func TestTenantIsolation(t *testing.T) {
	l, _ := newTestLimiter(1, 1)
	defer l.Close()

	if !l.Allow("a") {
		t.Fatal("tenant a first request should pass")
	}
	if !l.Allow("b") {
		t.Fatal("tenant b must not be affected by tenant a's consumption")
	}
	if l.Allow("a") {
		t.Fatal("tenant a should be exhausted")
	}
}

func TestEviction(t *testing.T) {
	l, now := newTestLimiter(1, 1)
	defer l.Close()

	l.Allow("stale")
	*now = now.Add(2 * time.Minute)
	l.evictIdle()
	if l.Tenants() != 0 {
		t.Fatalf("expected stale tenant evicted, have %d", l.Tenants())
	}
}

func TestConcurrentAccess(t *testing.T) {
	l := New(1000, 1000, time.Minute)
	defer l.Close()

	var wg sync.WaitGroup
	allowed := make([]int, 8)
	for w := 0; w < 8; w++ {
		wg.Add(1)
		go func(w int) {
			defer wg.Done()
			for i := 0; i < 500; i++ {
				if l.Allow("shared") {
					allowed[w]++
				}
			}
		}(w)
	}
	wg.Wait()

	total := 0
	for _, n := range allowed {
		total += n
	}
	// 4000 attempts against capacity 1000 (+ negligible refill during the test).
	if total < 1000 || total > 1100 {
		t.Fatalf("expected ~1000 allowed, got %d", total)
	}
}

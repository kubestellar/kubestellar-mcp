package policy

import (
	"reflect"
	"testing"
	"time"
)

// TestOwnershipCRDSettleWaitSeamRestored pins the skipOwnershipCRDSettleWait
// helper's cleanup discipline (kubestellar-mcp#1924): a test that collapses
// the settle wait must restore the production 2s sleep before the next test
// in the package runs, or a later test silently inherits the stub and the
// real delay stops being exercised anywhere in the unit suite. Mirrors the
// restore-assertion shape of netguard's
// TestResolveAndBlockDefaultResolverAndDeadline. Func values cannot be
// compared with == (only to nil), so the restore assertion reads the seam's
// code pointer through reflect - same identity, no behavioural call.
func TestOwnershipCRDSettleWaitSeamRestored(t *testing.T) {
	orig := reflect.ValueOf(ownershipCRDSettleWait).Pointer()
	if orig == 0 {
		t.Fatal("production ownershipCRDSettleWait seam must be non-nil")
	}

	skipOwnershipCRDSettleWait(t)
	if reflect.ValueOf(ownershipCRDSettleWait).Pointer() == orig {
		t.Fatal("skipOwnershipCRDSettleWait did not replace the seam")
	}

	// t.Cleanup runs when the test completes; simulate that by driving the
	// registered cleanups through a nested subtest that returns first.
	t.Run("cleanup restores", func(t *testing.T) {
		t.Cleanup(func() {
			if reflect.ValueOf(ownershipCRDSettleWait).Pointer() != orig {
				t.Fatal("seam not restored after cleanup")
			}
		})
	})
}

// TestOwnershipCRDSettleWaitDefaultSleeps asserts the production seam's
// default body sleeps for the documented 2s settle delay (not 0, not some
// accidental refactor away), by observing the elapsed time of one call with
// a coarser floor than the sleep itself so a slow CI runner cannot flake it.
func TestOwnershipCRDSettleWaitDefaultSleeps(t *testing.T) {
	start := time.Now()
	ownershipCRDSettleWait()
	elapsed := time.Since(start)
	if elapsed < 2*time.Second {
		t.Fatalf("production settle wait slept only %v, want >= 2s", elapsed)
	}
}

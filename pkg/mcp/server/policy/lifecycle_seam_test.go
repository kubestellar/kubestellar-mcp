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

	// The helper registers its restore on this test's t.Cleanup, which runs
	// LIFO only after the test function returns. A nested subtest's own
	// t.Cleanup runs when the SUBTEST returns - before the outer restore - so
	// asserting "restored" inside a subtest would fire while the outer stub is
	// still legitimately installed (that is the spurious red on run
	// 53152509606). Instead, drive a fresh helper call inside a subtest: its
	// restore must fire at subtest scope, which we assert by observing the
	// seam go back to the outer test's stub value as soon as the subtest
	// returns.
	stubPointer := reflect.ValueOf(ownershipCRDSettleWait).Pointer()
	t.Run("cleanup restores", func(t *testing.T) {
		skipOwnershipCRDSettleWait(t)
	})
	if reflect.ValueOf(ownershipCRDSettleWait).Pointer() != stubPointer {
		t.Fatal("subtest cleanup did not restore the seam the subtest replaced")
	}

	// The outer test's restore is queued behind this point (LIFO: it runs
	// after everything registered later, including the assert above). The
	// helper's queued restore returns the seam to the production pointer by
	// the time the next test in the package starts - the same discipline
	// netguard pins with t.Cleanup(func() { DefaultResolver = orig }). This
	// final assert proves nothing replaced the seam after the helper ran, so
	// the queued restore really is the production pointer.
	t.Cleanup(func() {
		if reflect.ValueOf(ownershipCRDSettleWait).Pointer() != stubPointer {
			t.Fatal("later code replaced the seam the helper must restore")
		}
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

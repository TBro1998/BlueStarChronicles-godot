package backend

import "testing"

func TestOperatorDrainGuard(t *testing.T) {
	a, w, r, _ := admissionFixture(t)
	secret := str(a.Config["server_secret"])
	member := a.Redeem(redeemData(issue(a, w, "alice"), r, w, 42), secret)
	count, err := ActiveCount(str(a.Config["database"]), false)
	if err != nil || count != 1 {
		t.Fatal(count, err)
	}
	a.Release(member, secret)
	count, err = ActiveCount(str(a.Config["database"]), false)
	if err != nil || count != 0 {
		t.Fatal(count, err)
	}
}

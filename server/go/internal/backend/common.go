// Package backend implements the admission, scheduling and global authority services.
package backend

import (
	"bytes"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"math"
	"net/http"
	"sort"
	"strconv"
	"strings"
	"time"
	"unicode/utf16"
)

type M = map[string]any
type Fault struct {
	Status int
	Code   string
}

func (e Fault) Error() string      { return e.Code }
func fail(status int, code string) { panic(Fault{status, code}) }
func require(ok bool, code string) {
	if !ok {
		fail(409, code)
	}
}
func must(err error) {
	if err != nil {
		panic(err)
	}
}
func obj(v any) M {
	if m, ok := v.(map[string]any); ok {
		return m
	}
	return M{}
}
func arr(v any) []any  { a, _ := v.([]any); return a }
func str(v any) string { s, _ := v.(string); return s }
func num(v any) float64 {
	switch x := v.(type) {
	case json.Number:
		f, _ := x.Float64()
		return f
	case int:
		return float64(x)
	case int64:
		return float64(x)
	case float64:
		return x
	}
	return 0
}
func integer(v any) bool {
	switch x := v.(type) {
	case int, int64:
		return true
	case json.Number:
		_, e := x.Int64()
		return e == nil
	}
	return false
}
func numeric(v any) bool {
	switch v.(type) {
	case int, int64, float64, json.Number:
		return !math.IsNaN(num(v)) && !math.IsInf(num(v), 0)
	}
	return false
}
func n(v any) int64          { return int64(num(v)) }
func truth(v any) bool       { return v == true }
func has(m M, k string) bool { _, ok := m[k]; return ok }
func fallback(m M, k string, v any) any {
	if x, ok := m[k]; ok {
		return x
	}
	return v
}
func newDecoder(r io.Reader) *json.Decoder { d := json.NewDecoder(r); d.UseNumber(); return d }

func decode(b []byte) any {
	d := json.NewDecoder(bytes.NewReader(b))
	d.UseNumber()
	var v any
	must(d.Decode(&v))
	var tail any
	if d.Decode(&tail) != io.EOF {
		panic(fmt.Errorf("trailing JSON"))
	}
	return v
}
func clone(v any) any { return decode([]byte(canonical(v))) }
func keys(m M) []string {
	k := make([]string, 0, len(m))
	for s := range m {
		k = append(k, s)
	}
	sort.Strings(k)
	return k
}

// canonical matches Python json.dumps(sort_keys=True,separators=(',',':'),ensure_ascii=True).
// Preserve integer versus float representation: existing event hashes depend on it.
func canonical(v any) string {
	switch x := v.(type) {
	case nil:
		return "null"
	case bool:
		if x {
			return "true"
		}
		return "false"
	case string:
		var b strings.Builder
		b.WriteByte('"')
		for _, r := range x {
			switch r {
			case '"', '\\':
				b.WriteByte('\\')
				b.WriteRune(r)
			case '\b':
				b.WriteString(`\b`)
			case '\f':
				b.WriteString(`\f`)
			case '\n':
				b.WriteString(`\n`)
			case '\r':
				b.WriteString(`\r`)
			case '\t':
				b.WriteString(`\t`)
			default:
				if r < 32 || r > 126 {
					if r > 0xffff {
						a, c := utf16.EncodeRune(r)
						fmt.Fprintf(&b, `\u%04x\u%04x`, a, c)
					} else {
						fmt.Fprintf(&b, `\u%04x`, r)
					}
				} else {
					b.WriteRune(r)
				}
			}
		}
		b.WriteByte('"')
		return b.String()
	case int:
		return strconv.Itoa(x)
	case int64:
		return strconv.FormatInt(x, 10)
	case json.Number:
		if integer(x) {
			return string(x)
		}
		f, e := x.Float64()
		must(e)
		return floatJSON(f)
	case float64:
		return floatJSON(x)
	case M:
		p := []string{}
		for _, k := range keys(x) {
			p = append(p, canonical(k)+":"+canonical(x[k]))
		}
		return "{" + strings.Join(p, ",") + "}"
	case []any:
		p := []string{}
		for _, y := range x {
			p = append(p, canonical(y))
		}
		return "[" + strings.Join(p, ",") + "]"
	default:
		panic(fmt.Errorf("unsupported JSON type %T", v))
	}
}
func floatJSON(f float64) string {
	if math.IsNaN(f) || math.IsInf(f, 0) {
		panic(fmt.Errorf("nonfinite JSON"))
	}
	a := math.Abs(f)
	if a != 0 && (a < 1e-4 || a >= 1e16) {
		return strconv.FormatFloat(f, 'e', -1, 64)
	}
	s := strconv.FormatFloat(f, 'f', -1, 64)
	if !strings.Contains(s, ".") {
		s += ".0"
	}
	return s
}
func equal(a, b any) bool { // Numeric equality follows Python dictionaries (1 == 1.0).
	if numeric(a) && numeric(b) {
		return num(a) == num(b)
	}
	switch x := a.(type) {
	case M:
		y, ok := b.(map[string]any)
		if !ok || len(x) != len(y) {
			return false
		}
		for k, v := range x {
			w, ok := y[k]
			if !ok || !equal(v, w) {
				return false
			}
		}
		return true
	case []any:
		y, ok := b.([]any)
		if !ok || len(x) != len(y) {
			return false
		}
		for i := range x {
			if !equal(x[i], y[i]) {
				return false
			}
		}
		return true
	}
	return canonical(a) == canonical(b)
}
func digest(v any) string  { return hash(canonical(v)) }
func hash(s string) string { h := sha256.Sum256([]byte(s)); return hex.EncodeToString(h[:]) }
func randomHex(size int) string {
	b := make([]byte, size)
	_, e := rand.Read(b)
	must(e)
	return hex.EncodeToString(b)
}
func secretEqual(a, b string) bool { return subtle.ConstantTimeCompare([]byte(a), []byte(b)) == 1 }
func BlockSecret(master, block string) string {
	h := hmac.New(sha256.New, []byte(master))
	h.Write([]byte(block))
	return hex.EncodeToString(h.Sum(nil))
}
// grid-v1 geometry. Mirrors server/world_data/grid.py; keep both in step.
const (
	GridStep          = 0.1
	GridColumns       = 3600
	GridCoveredRowMin = 300  // south edge -60°
	GridCoveredRowMax = 1727 // exclusive; last playable block ends at 82.7°
)

// BlockCenter returns the geographic center of a grid-v1 cell.
func BlockCenter(column, row int) (longitude, latitude float64) {
	return float64(column)*GridStep - 180 + GridStep/2, float64(row)*GridStep - 90 + GridStep/2
}

func BlockKey(block string) string {
	p := strings.Split(block, "/")
	if len(p) != 3 || p[0] != "grid-v1" {
		fail(404, "block_not_supported")
	}
	x, e := strconv.Atoi(p[1])
	y, e2 := strconv.Atoi(p[2])
	if e != nil || e2 != nil || x < 0 || x >= GridColumns || y < GridCoveredRowMin || y >= GridCoveredRowMax || fmt.Sprintf("grid-v1/%d/%d", x, y) != block {
		fail(404, "block_not_supported")
	}
	return hash(block)[:24]
}
func now() float64 { return float64(time.Now().UnixNano()) / 1e9 }

type DB interface {
	Exec(string, ...any) (sql.Result, error)
	QueryRow(string, ...any) *sql.Row
	Query(string, ...any) (*sql.Rows, error)
}

func exec(db DB, q string, a ...any) { _, e := db.Exec(q, a...); must(e) }
func jsonRow(db DB, q string, a ...any) M {
	var s string
	e := db.QueryRow(q, a...).Scan(&s)
	if e == sql.ErrNoRows {
		return nil
	}
	must(e)
	return obj(decode([]byte(s)))
}
func transaction(db *Database, fn func(DB)) {
	tx, e := db.Begin()
	must(e)
	defer tx.Rollback()
	// Serialize transactions in this namespace across database connections.
	// Admission and scheduler process ownership remains single-instance.
	_, e = tx.Exec("SELECT pg_advisory_xact_lock(hashtextextended(current_schema(), 0))")
	must(e)
	fn(databaseTx{tx})
	must(tx.Commit())
}
func request(client *http.Client, method, url, token string, body any) (M, int, error) {
	var data io.Reader
	if body != nil {
		data = strings.NewReader(canonical(body))
	}
	r, e := http.NewRequest(method, url, data)
	if e != nil {
		return nil, 0, e
	}
	r.Header.Set("Content-Type", "application/json")
	r.Header.Set("Authorization", "Bearer "+token)
	resp, e := client.Do(r)
	if e != nil {
		return nil, 0, e
	}
	defer resp.Body.Close()
	b, e := io.ReadAll(io.LimitReader(resp.Body, 64<<20))
	if e != nil {
		return nil, resp.StatusCode, e
	}
	var m M
	d := json.NewDecoder(bytes.NewReader(b))
	d.UseNumber()
	e = d.Decode(&m)
	return m, resp.StatusCode, e
}
func reply(w http.ResponseWriter, status int, v any) {
	b := canonical(v)
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("Content-Length", strconv.Itoa(len(b)))
	w.WriteHeader(status)
	io.WriteString(w, b)
}
func recoverHTTP(w http.ResponseWriter, defaultStatus int, defaultCode string) {
	if p := recover(); p != nil {
		if e, ok := p.(Fault); ok {
			reply(w, e.Status, M{"error": e.Code})
		} else {
			reply(w, defaultStatus, M{"error": defaultCode})
		}
	}
}
func body(r *http.Request, limit int64) M {
	if r.ContentLength <= 0 || r.ContentLength > limit || len(r.TransferEncoding) > 0 {
		fail(400, "invalid_body")
	}
	b, e := io.ReadAll(io.LimitReader(r.Body, limit+1))
	if e != nil || int64(len(b)) != r.ContentLength {
		fail(400, "invalid_body")
	}
	var v any
	func() {
		defer func() {
			if recover() != nil {
				fail(400, "invalid_body")
			}
		}()
		v = decode(b)
	}()
	m, ok := v.(map[string]any)
	if !ok {
		fail(400, "invalid_body")
	}
	return m
}
func bearer(r *http.Request) string {
	s := r.Header.Get("Authorization")
	if strings.HasPrefix(s, "Bearer ") {
		return s[7:]
	}
	return ""
}
func exact(m M, fields ...string) bool {
	if len(m) != len(fields) {
		return false
	}
	for _, f := range fields {
		if !has(m, f) {
			return false
		}
	}
	return true
}

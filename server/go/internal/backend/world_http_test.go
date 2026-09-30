package backend

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"runtime"
	"strings"
	"testing"
	"time"
)

type worldRoundTrip func(*http.Request) (*http.Response, error)

func (f worldRoundTrip) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

type worldRepeatReader struct{ left int64 }

func (r *worldRepeatReader) Read(b []byte) (int, error) {
	if r.left == 0 {
		return 0, io.EOF
	}
	if int64(len(b)) > r.left {
		b = b[:r.left]
	}
	for i := range b {
		b[i] = 'x'
	}
	r.left -= int64(len(b))
	return len(b), nil
}

type worldCountWriter struct {
	header  http.Header
	status  int
	bytes   int64
	largest int
}

func (w *worldCountWriter) Header() http.Header  { return w.header }
func (w *worldCountWriter) WriteHeader(code int) { w.status = code }
func (w *worldCountWriter) Write(b []byte) (int, error) {
	w.bytes += int64(len(b))
	if len(b) > w.largest {
		w.largest = len(b)
	}
	return len(b), nil
}

func worldHTTPFixture(transport worldRoundTrip) *AdmissionService {
	return &AdmissionService{Config: M{"multi_block": true, "world_token": "world-test-secret"},
		Single: &Admission{Identity: func(token string) string {
			if token != "client-test-token" {
				fail(401, "identity_rejected")
			}
			return "actor"
		}}, Client: &http.Client{Transport: transport}, Services: map[string]*Admission{}}
}
func worldClientRequest(path string) *http.Request {
	r := httptest.NewRequest("POST", path, strings.NewReader(`{"block_id":"grid-v1/3194/1254"}`))
	r.Header.Set("Authorization", "Bearer client-test-token")
	return r
}
func worldJSONResponse(body string) *http.Response {
	return &http.Response{StatusCode: 200, Header: http.Header{"Content-Type": []string{"application/json"}},
		ContentLength: int64(len(body)), Body: io.NopCloser(strings.NewReader(body))}
}

func TestWorldHTTPStreamsLargePayloadWithoutWholeBodyAllocation(t *testing.T) {
	const size int64 = 60 << 20
	service := worldHTTPFixture(func(r *http.Request) (*http.Response, error) {
		if r.URL.Host != "world-data:8766" || !strings.HasSuffix(r.URL.Path, "/data") ||
			r.Header.Get("Authorization") != "Bearer world-test-secret" || r.Header.Get("Accept-Encoding") != "identity" {
			t.Fatal("upstream request contract")
		}
		prefix, suffix := `{"padding":"`, `"}`
		body := io.MultiReader(strings.NewReader(prefix), &worldRepeatReader{left: size - int64(len(prefix)+len(suffix))}, strings.NewReader(suffix))
		return &http.Response{StatusCode: 200, ContentLength: size, Header: http.Header{"Content-Type": []string{"application/json; charset=utf-8"}},
			Body: io.NopCloser(body)}, nil
	})
	writer := &worldCountWriter{header: make(http.Header)}
	var before, after runtime.MemStats
	runtime.ReadMemStats(&before)
	service.ServeHTTP(writer, worldClientRequest("/v1/worlds/data"))
	runtime.ReadMemStats(&after)
	if writer.status != 200 || writer.bytes != size || writer.largest > 1<<20 {
		t.Fatal(writer)
	}
	if allocated := after.TotalAlloc - before.TotalAlloc; allocated > 4<<20 {
		t.Fatalf("stream allocated %d bytes", allocated)
	}
	if writer.Header().Get("Content-Length") != "62914560" || writer.Header().Get("Cache-Control") != "no-store" {
		t.Fatal(writer.header)
	}
}

func TestWorldHTTPPreservesPayloadBytesAndAuthenticates(t *testing.T) {
	body := "{\n  \"terrain\": {\"label\":\"海岸\", \"n\":1.000}, \"water\":null\n}"
	calls := 0
	s := worldHTTPFixture(func(r *http.Request) (*http.Response, error) { calls++; return worldJSONResponse(body), nil })
	w := httptest.NewRecorder()
	s.ServeHTTP(w, worldClientRequest("/v1/worlds/data"))
	if w.Code != 200 || w.Body.String() != body {
		t.Fatal(w.Code, w.Body.String())
	}
	r := worldClientRequest("/v1/worlds/data")
	r.Header.Set("Authorization", "Bearer invalid")
	w = httptest.NewRecorder()
	s.ServeHTTP(w, r)
	if w.Code != 401 || calls != 1 {
		t.Fatal("unauthorized upstream access", w.Code, calls)
	}
}

func TestWorldHTTPRejectsInvalidStreamFramingBeforeReading(t *testing.T) {
	for _, kind := range []string{"oversize", "unknown-length", "empty", "html", "compressed", "upstream-error"} {
		t.Run(kind, func(t *testing.T) {
			s := worldHTTPFixture(func(r *http.Request) (*http.Response, error) {
				response := worldJSONResponse(`{}`)
				switch kind {
				case "oversize":
					response.ContentLength = maxWorldPayloadBytes + 1
				case "unknown-length":
					response.ContentLength = -1
				case "empty":
					response.ContentLength = 0
				case "html":
					response.Header.Set("Content-Type", "text/html")
				case "compressed":
					response.Header.Set("Content-Encoding", "gzip")
				case "upstream-error":
					response.StatusCode = 503
				}
				return response, nil
			})
			w := httptest.NewRecorder()
			s.ServeHTTP(w, worldClientRequest("/v1/worlds/data"))
			if w.Code != 503 || !strings.Contains(w.Body.String(), "world_data_unavailable") {
				t.Fatal(w.Code, w.Body.String())
			}
			if len(s.worldDownloads) != 0 {
				t.Fatal("download slot leaked")
			}
		})
	}
}

func TestWorldHTTPDownloadConcurrencyIsBounded(t *testing.T) {
	s := worldHTTPFixture(func(r *http.Request) (*http.Response, error) {
		t.Fatal("busy request reached upstream")
		return nil, nil
	})
	s.worldDownloads = make(chan struct{}, 2)
	s.worldDownloads <- struct{}{}
	s.worldDownloads <- struct{}{}
	w := httptest.NewRecorder()
	s.ServeHTTP(w, worldClientRequest("/v1/worlds/data"))
	if w.Code != 503 || !strings.Contains(w.Body.String(), "world_download_busy") {
		t.Fatal(w.Code, w.Body.String())
	}
}

func TestWorldHTTPTruncatedStreamFailsAtClientTransport(t *testing.T) {
	s := worldHTTPFixture(func(r *http.Request) (*http.Response, error) {
		response := worldJSONResponse(`{"partial":`)
		response.ContentLength += 20
		return response, nil
	})
	server := httptest.NewServer(s)
	defer server.Close()
	r := worldClientRequest("/v1/worlds/data")
	r.RequestURI = ""
	r.URL.Scheme = "http"
	r.URL.Host = strings.TrimPrefix(server.URL, "http://")
	response, err := server.Client().Do(r)
	if err != nil {
		t.Fatal(err)
	}
	defer response.Body.Close()
	_, err = io.ReadAll(response.Body)
	if !errors.Is(err, io.ErrUnexpectedEOF) {
		t.Fatalf("expected transport truncation, got %v", err)
	}
}

func TestWorldHTTPCancellationReleasesUpstreamAndSlot(t *testing.T) {
	entered := make(chan struct{})
	done := make(chan struct{})
	s := worldHTTPFixture(func(r *http.Request) (*http.Response, error) {
		close(entered)
		<-r.Context().Done()
		return nil, r.Context().Err()
	})
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	r := worldClientRequest("/v1/worlds/data").WithContext(ctx)
	go func() { s.ServeHTTP(httptest.NewRecorder(), r); close(done) }()
	select {
	case <-entered:
	case <-time.After(2 * time.Second):
		t.Fatal("upstream never entered")
	}
	cancel()
	select {
	case <-done:
	case <-time.After(2 * time.Second):
		t.Fatal("cancel did not release relay")
	}
	if len(s.worldDownloads) != 0 {
		t.Fatal("download slot leaked after cancel")
	}
}

func TestWorldHTTPControlRepliesAreSmallAndStrict(t *testing.T) {
	for _, body := range []string{strings.Repeat("x", int(maxWorldControlBytes)+1), `{} {}`, `null`, `not json`} {
		s := worldHTTPFixture(func(r *http.Request) (*http.Response, error) { return worldJSONResponse(body), nil })
		reject(t, "world_data_unavailable", func() { s.requestWorld(context.Background(), "/v1/worlds", nil) })
	}
	for _, v := range []any{json.Number("-1"), json.Number("1.5"), json.Number("9223372036854775808"), "30", true} {
		reject(t, "world_data_unavailable", func() { worldResources(M{"scrap": v, "grain": json.Number("10")}) })
	}
}

func TestWorldHTTPPrepareUsesOnlySummaryAndKeepsGenesis(t *testing.T) {
	block := "grid-v1/3194/1254"
	scrap := 30
	dataCalls := 0
	s := worldHTTPFixture(func(r *http.Request) (*http.Response, error) {
		switch r.URL.Path {
		case "/v1/worlds":
			return worldJSONResponse(canonical(M{"block_id": block, "state": "ready"})), nil
		case "/v1/worlds/" + block + "/summary":
			return worldJSONResponse(canonical(M{"block_id": block, "state": "ready", "resources": M{"scrap": scrap, "grain": 20}})), nil
		default:
			dataCalls++
			return worldJSONResponse(`{"forbidden":"full geometry"}`), nil
		}
	})
	s.Journal = NewJournal(testDatabase(t))
	defer s.Journal.Close()
	s.Services[block] = &Admission{}
	for i := 0; i < 2; i++ {
		w := httptest.NewRecorder()
		s.ServeHTTP(w, worldClientRequest("/v1/worlds/prepare"))
		if w.Code != 200 {
			t.Fatal(w.Code, w.Body.String())
		}
		scrap = 999
	}
	resources := obj(obj(s.Journal.Read(block)["state"])["resources"])
	if dataCalls != 0 || n(resources["scrap"]) != 30 || n(resources["grain"]) != 20 {
		t.Fatal(dataCalls, resources)
	}
}

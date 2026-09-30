package backend

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"log"
	"mime"
	"net/http"
	"strconv"
	"strings"
	"time"
)

const maxWorldControlBytes int64 = 64 << 10
const maxWorldPayloadBytes int64 = 64 << 20

func (s *AdmissionService) worldRequest(ctx context.Context, path string, data any) *http.Request {
	method := http.MethodGet
	var body io.Reader
	if data != nil {
		method = http.MethodPost
		body = strings.NewReader(canonical(data))
	}
	r, err := http.NewRequestWithContext(ctx, method, "http://world-data:8766"+path, body)
	must(err)
	r.Header.Set("Content-Type", "application/json")
	r.Header.Set("Authorization", "Bearer "+str(s.Config["world_token"]))
	// The size bound and Content-Length apply to uncompressed JSON bytes.
	r.Header.Set("Accept-Encoding", "identity")
	return r
}

// Control-plane replies are tiny. Never decode a world's geometry into M here.
func (s *AdmissionService) requestWorld(ctx context.Context, path string, data any) M {
	resp, err := s.Client.Do(s.worldRequest(ctx, path, data))
	if err != nil {
		fail(503, "world_data_unavailable")
	}
	defer resp.Body.Close()
	if resp.StatusCode >= 400 || resp.ContentLength > maxWorldControlBytes {
		fail(503, "world_data_unavailable")
	}
	b, err := io.ReadAll(io.LimitReader(resp.Body, maxWorldControlBytes+1))
	if err != nil || int64(len(b)) > maxWorldControlBytes {
		fail(503, "world_data_unavailable")
	}
	var value M
	decoder := json.NewDecoder(bytes.NewReader(b))
	decoder.UseNumber()
	if err := decoder.Decode(&value); err != nil || value == nil {
		fail(503, "world_data_unavailable")
	}
	var extra any
	if decoder.Decode(&extra) != io.EOF {
		fail(503, "world_data_unavailable")
	}
	return value
}

func worldResources(resources M) M {
	if !exact(resources, "scrap", "grain") {
		fail(503, "world_data_unavailable")
	}
	result := M{}
	for _, key := range []string{"scrap", "grain"} {
		value, ok := resources[key].(json.Number)
		if !ok {
			fail(503, "world_data_unavailable")
		}
		number, err := value.Int64()
		if err != nil || number < 0 {
			fail(503, "world_data_unavailable")
		}
		result[key] = number
	}
	return result
}

// StreamWorld relays the authoritative, already validated world bytes unchanged.
// Parsing/re-encoding a 60 MB map here exceeded the admission container's 256 MiB.
func (s *AdmissionService) StreamWorld(w http.ResponseWriter, r *http.Request, d M, token string) {
	s.Single.Identity(token)
	block := str(d["block_id"])
	BlockKey(block)
	s.Mu.Lock()
	if s.worldDownloads == nil {
		s.worldDownloads = make(chan struct{}, 2)
	}
	slots := s.worldDownloads
	s.Mu.Unlock()
	select {
	case slots <- struct{}{}:
		defer func() { <-slots }()
	case <-r.Context().Done():
		return
	default:
		fail(503, "world_download_busy")
	}
	client := *s.Client
	client.Timeout = 30 * time.Second
	resp, err := client.Do(s.worldRequest(r.Context(), "/v1/worlds/"+block+"/data", nil))
	if err != nil {
		fail(503, "world_data_unavailable")
	}
	defer resp.Body.Close()
	contentType, _, typeErr := mime.ParseMediaType(resp.Header.Get("Content-Type"))
	if resp.StatusCode != http.StatusOK || typeErr != nil || contentType != "application/json" ||
		resp.ContentLength <= 0 || resp.ContentLength > maxWorldPayloadBytes || resp.Header.Get("Content-Encoding") != "" {
		fail(503, "world_data_unavailable")
	}
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("Content-Length", strconv.FormatInt(resp.ContentLength, 10))
	w.WriteHeader(http.StatusOK)
	// CopyN is bounded, does not allocate a full payload, and stops reading as soon
	// as the client disconnects. Content-Length makes short upstream bodies fail
	// at the receiving HTTP transport rather than look like successful JSON.
	if _, err := io.CopyN(w, resp.Body, resp.ContentLength); err != nil {
		log.Printf("world payload stream interrupted for %s: %v", block, err)
	}
}

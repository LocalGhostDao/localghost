package egress

// A REQUEST THAT CARRIES A KEY OF THE PERSON'S. The feeds and the tickers are asked for by nobody
// in particular; an account of the person's on somebody's site is not. Two things differ from
// Get, both so that the key goes to the one host it is for and nowhere else: no redirect is
// followed at all (a 3xx comes back as its status), and the key is only ever a header, never
// part of an address, where a log would keep it.

import (
	"bytes"
	"context"
	"errors"
	"io"
	"net/http"
	"time"
)

// GetKeyed is Get with a bearer. An empty bearer sends none: the same rules, no key.
func (c *Client) GetKeyed(ctx context.Context, id, url, bearer string) (Fetched, error) {
	return c.keyed(ctx, id, http.MethodGet, url, bearer, nil)
}

// PostJSON sends a JSON body, with the same rules.
func (c *Client) PostJSON(ctx context.Context, id, url string, body []byte) (Fetched, error) {
	return c.keyed(ctx, id, http.MethodPost, url, "", body)
}

func (c *Client) keyed(ctx context.Context, id, method, url, bearer string, body []byte) (Fetched, error) {
	start := time.Now()
	out := Fetched{ID: id}
	req, err := http.NewRequestWithContext(ctx, method, url, bytes.NewReader(body))
	if err != nil {
		out.Error = "bad address"
		return out, nil
	}
	req.Header.Set("User-Agent", UA)
	req.Header.Set("Accept", "application/json")
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	if bearer != "" {
		req.Header.Set("Authorization", "Bearer "+bearer)
	}
	hc := *c.hc
	hc.CheckRedirect = func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }
	resp, err := hc.Do(req)
	if err != nil {
		if ctx.Err() != nil {
			return out, ctx.Err()
		}
		out.Error = clip(err.Error(), 160)
		return out, nil
	}
	defer resp.Body.Close()
	out.Status = resp.StatusCode
	b, err := io.ReadAll(io.LimitReader(resp.Body, maxBody))
	if err != nil && !errors.Is(err, io.EOF) {
		out.Error = "read: " + clip(err.Error(), 120)
		return out, nil
	}
	out.Body = string(b)
	out.TookMs = int(time.Since(start).Milliseconds())
	return out, nil
}

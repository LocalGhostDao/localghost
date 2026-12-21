package secd

// THE PERSON'S ANCHOR TERMINAL ACCOUNT, linked and unlinked from the phone; ghost.synthd reads it
// (cmd/ghost.synthd/anchor.go, docs/ANCHOR.md). The key passes through here once on its way into
// the vault and is never read back: every answer says only whether there is one.
//
// And their public commits on GitHub (cmd/ghost.synthd/github.go), the same way with no key at all.

import (
	"encoding/json"
	"fmt"
	"net/http"
	"time"

	"github.com/LocalGhostDao/localghost/server/internal/ctlsock"
)

type anchorRequest struct {
	User   string `json:"user"`
	Key    string `json:"key"`    // an invite code (inv_…) or an agent's token (agt_…); "" for the public page alone
	Now    bool   `json:"now"`    // read it now
	Forget bool   `json:"forget"` // unlink, and drop the memories it brought
}

// githubRequest is what the phone may ask of the GitHub account's row.
type githubRequest struct {
	User   string `json:"user"`
	Now    bool   `json:"now"`
	Forget bool   `json:"forget"`
}

// handleAnchor , GET and POST /v1/anchor.
func (s *Server) handleAnchor(w http.ResponseWriter, r *http.Request) { s.workAccount(w, r, "anchor") }

// handleGitHub , GET and POST /v1/github.
func (s *Server) handleGitHub(w http.ResponseWriter, r *http.Request) { s.workAccount(w, r, "github") }

// workAccount passes a request about one of the two accounts to ghost.synthd, whose control
// command and answer both go by the account's name.
func (s *Server) workAccount(w http.ResponseWriter, r *http.Request, account string) {
	if !s.session.Valid(bearer(r)) || (r.Method != http.MethodGet && r.Method != http.MethodPost) {
		s.appearsDown(w)
		return
	}
	mounted, ok := s.mountedSlot()
	if !ok {
		s.appearsDown(w)
		return
	}
	args, wait := map[string]any{}, 8*time.Second
	if r.Method == http.MethodPost {
		var in anchorRequest
		if json.NewDecoder(http.MaxBytesReader(w, r.Body, 4096)).Decode(&in) != nil || len(in.User) > 60 || len(in.Key) > 200 {
			http.Error(w, "{\"user\":\"…\",\"key\":\"…\"}", http.StatusBadRequest)
			return
		}
		switch {
		case in.Forget:
			args["forget"] = true
		case in.User != "" || (in.Key != "" && account == "anchor"):
			args["user"], wait = in.User, 110*time.Second
			if account == "anchor" {
				args["key"] = in.Key
			}
		case in.Now:
			args["now"], wait = true, 110*time.Second
		default:
			http.Error(w, "{\"user\":\"…\",\"key\":\"…\"}", http.StatusBadRequest)
			return
		}
	}
	runDir := fmt.Sprintf("%s/mnt/slot%d/run", s.cfg.StateDir, mounted)
	resp, err := ctlsock.NewClientTimeout("ghost.synthd", runDir, wait).Call(account, args)
	switch {
	case err != nil:
		writeJSON(w, map[string]any{"ok": false, "why": "the box did not answer"})
	case !resp.OK:
		writeJSON(w, map[string]any{"ok": false, "why": resp.Err})
	default:
		writeJSON(w, map[string]any{"ok": true, account: resp.Data})
	}
}

// anchorSource is the account's row under INTEGRATIONS.
func anchorSource(m map[string]any, ok bool, now time.Time) sourceDoc {
	d := sourceDoc{ID: "anchor", Name: "Anchor Terminal"}
	st := sub(m, "state")
	hasKey, _ := m["hasKey"].(bool)
	switch user := str(m, "user"); {
	case !ok:
		d.State, d.Line = "unknown", "the box did not say (synthd not up?)"
		return d
	case user == "":
		d.State, d.Line = "off", "not linked"
		d.Detail = "what you work on and how, from your showcase on anchorterminal.com, kept as memories: link it in SETTINGS"
		return d
	default:
		n := int(num(m, "memories"))
		d.State, d.Line = "ready", fmt.Sprintf("%s's showcase · %d memories of your work", user, n)
		if n == 1 {
			d.Line = user + "'s showcase · 1 memory of your work"
		}
		at := int64(num(st, "at"))
		if at == 0 {
			d.State, d.Line = "partial", user+"'s showcase, not read yet"
		}
		row := func(name, role, why string) {
			f := sourceFrom{Name: name, Role: role, State: "ok"}
			if why != "" {
				f.State, f.Role, d.State = "late", why, "partial"
			}
			d.From = append(d.From, f)
		}
		row("The showcase", "your projects, your tools, how your agents say you work, what was done each day: the public page, read without a key", str(st, "showcase"))
		if hasKey {
			role := fmt.Sprintf("%d decisions and their reasons, read with your key", int(num(st, "decisions")))
			if left := int(num(st, "leftOut")); left > 0 {
				role += fmt.Sprintf(" (%d about your machines and accounts left there)", left)
			}
			row("Your room", role, str(st, "room"))
		} else {
			d.From = append(d.From, sourceFrom{Name: "Your room", Role: "what you decided and why: needs a key", State: "off"})
		}
		if at > 0 {
			d.Detail = "read " + agoWords(now.Unix()-at) + " ago by the box, every six hours; nothing is written there"
		}
	}
	return d
}

// githubSource is the public commits' row.
func githubSource(m map[string]any, ok bool, now time.Time) sourceDoc {
	d := sourceDoc{ID: "github", Name: "GitHub"}
	st := sub(m, "state")
	user := str(m, "user")
	if !ok {
		d.State, d.Line = "unknown", "the box did not say (synthd not up?)"
		return d
	}
	if user == "" {
		d.State, d.Line = "off", "not linked"
		d.Detail = "what you committed each day in public repositories, kept as memories: give your name there in SETTINGS"
		return d
	}
	n := int(num(m, "memories"))
	d.State, d.Line = "ready", fmt.Sprintf("%s's public commits · %d memories of your work", user, n)
	if n == 1 {
		d.Line = user + "'s public commits · 1 memory of your work"
	}
	at := int64(num(st, "at"))
	if at == 0 {
		d.State, d.Line = "partial", user+"'s public commits, not read yet"
		return d
	}
	d.Detail = "read " + agoWords(now.Unix()-at) + " ago by the box, every six hours, without a key"
	if why := str(st, "why"); why != "" {
		d.State, d.Detail = "partial", why
	}
	return d
}

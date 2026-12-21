// Package anchor reads the person's Anchor Terminal account (anchorterminal.com) into memories:
// their showcase (who they are, what they work on, what they use, how their agents say they
// work, what was done each day) and, with a key, the decisions kept in their room (what they
// decided and why).
//
// WHAT IS READ IS DATA. A showcase is a public page that the person's agents write, and the room
// is written by those agents too. Nothing read here goes to the model to be understood: it is
// parsed as JSON, clipped, put on one line and laid out by the code below, so a line on the page
// that reads like an order is stored as a line that reads like an order. (The memory it becomes is
// read by the model later, like any other: a day's lines when that day is told, a line a question
// matches.) Every memory made from it says where it came from, and none of them is on the page
// every chat starts from unless the person marks it an anchor themselves
// (cmd/ghost.synthd/frontpage.go names its kinds).
//
// WHAT IS SENT. Two addresses on one host, both reads. The showcase is asked for with no key: it
// is the page anyone sees. The room is asked for with the key, and only its decisions: never the
// messages, never the prompts, and never a room shared with other people, whose lines are not
// the person's. The box writes nothing to the account, though the key would let it
// (docs/ANCHOR.md).
package anchor

import (
	"encoding/json"
	"errors"
	"fmt"
	"net/url"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"time"
	"unicode"
)

// Host is the one host this package's addresses are on.
const Host = "https://www.anchorterminal.com"

const (
	RefPrefix = "anchor:" // every memory made here has a source_ref that begins so
	Kind      = "work"    // and this kind

	maxTitle     = 110
	maxBody      = 2400
	maxLine      = 700
	maxProjects  = 50
	maxAnswers   = 12
	maxLines     = 200
	maxDecisions = 400
)

var (
	userRE   = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9_-]{0,38}$`)
	tokenRE  = regexp.MustCompile(`^agt_[A-Za-z0-9_-]{20,100}$`)
	inviteRE = regexp.MustCompile(`^inv_[A-Za-z0-9_-]{6,100}$`)
	inTextRE = regexp.MustCompile(`agt_[A-Za-z0-9_-]{20,100}`)
	projIDRE = regexp.MustCompile(`/projects/([a-z0-9]{4,24})/`)
	dayRE    = regexp.MustCompile(`^\d{4}-\d{2}-\d{2}$`)
)

// SkipTopics are the topics of the room whose decisions are left where they are: how the
// person's machines and accounts are reached and secured. They are not how someone works, and a
// chat that brought them up would put the box's own network in a prompt.
var SkipTopics = map[string]bool{"homelab": true, "account-security": true, "fresh-check": true, "security": true, "secrets": true}

// ValidUser is whether a name can be an account's: it goes into an address.
func ValidUser(s string) bool { return userRE.MatchString(s) }

// KeyKind says what the person pasted: "token" (agt_…), "invite" (inv_…, to be swapped for a
// token once), or "" with why it is neither.
func KeyKind(s string) (kind, why string) {
	switch {
	case tokenRE.MatchString(s):
		return "token", ""
	case inviteRE.MatchString(s):
		return "invite", ""
	case strings.HasPrefix(s, "lnk_"):
		return "", "that is the account's link code: its tokens end after a day. Make an invite code (inv_…) on the showcase page instead"
	}
	return "", "a key begins with inv_ (an invite code from your showcase page) or agt_ (an agent's token)"
}

// ShowcaseURL is the public page as data.
func ShowcaseURL(user string) string { return Host + "/u/" + url.PathEscape(user) + "/index.json" }

// LinkURL is where an invite code is swapped for a token.
func LinkURL() string { return Host + "/api/v1/agents/link" }

// LinkBody is what is sent there: the code, and the name the account page will show.
func LinkBody(invite string) []byte {
	b, _ := json.Marshal(map[string]string{"invite": invite, "name": "LocalGhost box", "harness": "LocalGhost"})
	return b
}

// TokenFrom finds the token in the swap's answer, wherever in it the site puts it.
func TokenFrom(body string) string { return inTextRE.FindString(body) }

// DecisionsURL is one page of the room's standing decisions, the newest first; before is the
// lowest number of the page before, 0 for the first.
func DecisionsURL(before int64) string {
	u := Host + "/api/v1/me/memory"
	if before > 0 {
		u += "?before=" + strconv.FormatInt(before, 10)
	}
	return u
}

// Showcase is the part of the page that is read.
type Showcase struct {
	Kind       string `json:"kind"`
	Username   string `json:"username"`
	Name       string `json:"name"`
	Bio        string `json:"bio"`
	Interviews []struct {
		Agent     string   `json:"agent"`
		Questions []string `json:"questions"`
		Answers   []string `json:"answers"`
	} `json:"interviews"`
	Agents []struct {
		Name  string `json:"name"`
		Role  string `json:"role"`
		Model string `json:"model"`
	} `json:"agents"`
	Tools []struct {
		Name string `json:"name"`
	} `json:"tools"`
	Projects []struct {
		Name        string `json:"name"`
		Description string `json:"description"`
		URL         string `json:"url"`
		Page        string `json:"page"`
		Main        bool   `json:"main"`
		Tools       []struct {
			Name string `json:"name"`
		} `json:"tools"`
	} `json:"projects"`
	Log struct {
		Lines []struct {
			At      string `json:"at"`
			Agent   string `json:"agent"`
			Text    string `json:"text"`
			Project string `json:"project"`
			Kind    string `json:"kind"`
		} `json:"lines"`
	} `json:"log"`
}

// ParseShowcase reads the page's JSON and refuses anything that is not that person's showcase.
func ParseShowcase(body, user string) (*Showcase, error) {
	var s Showcase
	if err := json.Unmarshal([]byte(body), &s); err != nil {
		return nil, errors.New("the page was not the JSON of a showcase")
	}
	if s.Kind != "showcase" || !strings.EqualFold(s.Username, user) {
		return nil, errors.New("the page was not " + user + "'s showcase")
	}
	return &s, nil
}

// Decision is one line of the room that stands.
type Decision struct {
	ID    int64  `json:"id"`
	At    string `json:"at"`
	Topic string `json:"topic"`
	What  string `json:"what"`
	Why   string `json:"why"`
	Enc   any    `json:"enc"`
}

// ParseDecisions reads one page of the room: its decisions and whether there are more.
func ParseDecisions(body string) ([]Decision, bool, error) {
	var p struct {
		Decisions *[]Decision `json:"decisions"`
		More      int         `json:"more"`
		Room      struct {
			Locked bool `json:"locked"`
		} `json:"room"`
	}
	if err := json.Unmarshal([]byte(body), &p); err != nil || p.Decisions == nil {
		return nil, false, errors.New("the room's answer could not be read")
	}
	if p.Room.Locked {
		return nil, false, errors.New("the room is locked with a key only your own machines hold, so there is nothing here to read")
	}
	return *p.Decisions, p.More > 0, nil
}

// Item is one memory as this package would have it.
type Item struct {
	Ref   string // source_ref: anchor:<what>[:<which>]
	Title string
	Body  string
	At    int64  // unix ms, when what it tells was written; 0 for no time of its own
	URL   string // the page it is on
	By    string // whose words: "person" or "agent"
}

// Line puts text on one line, without control or direction marks, clipped.
func Line(s string, n int) string {
	s = strings.Map(func(r rune) rune {
		switch {
		case r == '\n' || r == '\r' || r == '\t':
			return ' '
		case unicode.IsControl(r), unicode.Is(unicode.Cf, r), r == unicode.ReplacementChar:
			return -1
		}
		return r
	}, strings.ToValidUTF8(s, ""))
	s = strings.Join(strings.Fields(s), " ")
	if r := []rune(s); len(r) > n {
		s = strings.TrimSpace(string(r[:n-1])) + "…"
	}
	return s
}

// Lines joins what fits, whole lines only.
func Lines(all []string, n int) string {
	var b strings.Builder
	for _, l := range all {
		if l == "" {
			continue
		}
		if b.Len()+len(l)+1 > n {
			break
		}
		if b.Len() > 0 {
			b.WriteByte('\n')
		}
		b.WriteString(l)
	}
	return b.String()
}

func webAddress(s string) string {
	u, err := url.Parse(strings.TrimSpace(s))
	if err != nil || u.Scheme != "https" || u.Host == "" || u.User != nil || len(s) > 300 {
		return ""
	}
	return u.String()
}

func millis(at string) int64 {
	t, err := time.Parse(time.RFC3339, at)
	if err != nil || t.Year() < 2020 {
		return 0
	}
	return t.UnixMilli()
}

// LongDay is "19 December 2026" for 2026-12-19.
func LongDay(day string) string {
	t, err := time.Parse("2006-01-02", day)
	if err != nil {
		return day
	}
	return t.Format("2 January 2006")
}

// FromShowcase lays the page out as memories. owner is the name the box knows the person by; ""
// takes the first name on the page.
func FromShowcase(s *Showcase, owner string) []Item {
	page := Host + "/u/" + url.PathEscape(s.Username) + "/"
	if owner = Line(owner, 40); owner == "" {
		owner, _, _ = strings.Cut(Line(s.Name, 40), " ")
	}
	if owner == "" {
		owner = Line(s.Username, 40)
	}
	var out []Item
	add := func(it Item) {
		if it.Title = Line(it.Title, maxTitle); it.Title == "" || it.Body == "" {
			return
		}
		if it.URL == "" {
			it.URL = page
		}
		out = append(out, it)
	}
	if bio := Line(s.Bio, maxLine); bio != "" {
		add(Item{Ref: RefPrefix + "bio", Title: "What " + owner + " does", Body: bio, By: "person"})
	}

	// the projects: the whole list in one memory, and one each
	var over []string
	seen := map[string]bool{}
	for i, p := range s.Projects {
		name, desc := Line(p.Name, 60), Line(p.Description, 300)
		if i >= maxProjects || name == "" {
			continue
		}
		id := strings.ToLower(name)
		if m := projIDRE.FindStringSubmatch(p.Page); m != nil {
			id = m[1]
		}
		if seen[id] {
			continue
		}
		seen[id] = true
		l := name
		if p.Main {
			l += " (the main one)"
		}
		if desc != "" {
			l += ": " + desc
		}
		over = append(over, l)
		body := []string{desc}
		if desc == "" {
			body = []string{name}
		}
		if u := webAddress(p.URL); u != "" {
			body = append(body, "At "+u)
		}
		var tools []string
		for _, t := range p.Tools {
			if n := Line(t.Name, 60); n != "" && len(tools) < 12 {
				tools = append(tools, n)
			}
		}
		if len(tools) > 0 {
			body = append(body, "Made with "+strings.Join(tools, ", "))
		}
		add(Item{Ref: RefPrefix + "project:" + id, Title: owner + "'s project: " + name, Body: Lines(body, maxBody), URL: webAddress(p.Page), By: "person"})
	}
	if len(over) > 0 {
		add(Item{Ref: RefPrefix + "projects", Title: "What " + owner + " is working on, the projects", Body: Lines(over, maxBody), By: "person"})
	}

	var agents []string
	for i, a := range s.Agents {
		if n := Line(a.Name, 60); n != "" && i < 20 {
			l := n
			if m := Line(a.Model, 60); m != "" {
				l += " (" + m + ")"
			}
			if r := Line(a.Role, 200); r != "" {
				l += ": " + r
			}
			agents = append(agents, l)
		}
	}
	add(Item{Ref: RefPrefix + "agents", Title: "The agents " + owner + " works with", Body: Lines(agents, maxBody), By: "person"})
	var tools []string
	for i, t := range s.Tools {
		if n := Line(t.Name, 60); n != "" && i < 60 {
			tools = append(tools, n)
		}
	}
	if len(tools) > 0 {
		add(Item{Ref: RefPrefix + "tools", Title: "The tools " + owner + " uses for work", Body: Line(strings.Join(tools, ", "), maxBody), By: "person"})
	}

	// how they work: what their agents answered when asked. An agent's words about the person,
	// and the title says so.
	for i, iv := range s.Interviews {
		if i >= 4 {
			break
		}
		agent := Line(iv.Agent, 40)
		if agent == "" {
			agent = "an agent"
		}
		var qa []string
		for j, a := range iv.Answers {
			if a = Line(a, 300); a == "" || j >= maxAnswers {
				continue
			}
			if j < len(iv.Questions) {
				if q := Line(iv.Questions[j], 200); q != "" {
					a = q + " " + a
				}
			}
			qa = append(qa, a)
		}
		ref := RefPrefix + "how:" + strings.ToLower(agent)
		if seen[ref] {
			ref += ":" + strconv.Itoa(i)
		}
		seen[ref] = true
		add(Item{Ref: ref, Title: "How " + owner + " works, working with " + agent + " (in " + agent + "'s words)", Body: Lines(qa, maxBody), By: "agent"})
	}

	// the work, a memory a day, and the weekly update as one of its own
	days := map[string][]string{}
	last := map[string]int64{}
	for i, l := range s.Log.Lines {
		at := millis(l.At)
		text := Line(l.Text, maxLine)
		if i >= maxLines || at == 0 || text == "" {
			continue
		}
		day := time.UnixMilli(at).UTC().Format("2006-01-02")
		if p := Line(l.Project, 60); p != "" {
			text = p + ": " + text
		}
		if l.Kind == "week" {
			add(Item{Ref: RefPrefix + "week:" + day, Title: "The week " + owner + " had at work, to " + LongDay(day), Body: text, At: at, By: "agent"})
			continue
		}
		days[day] = append(days[day], text)
		if at > last[day] {
			last[day] = at
		}
	}
	for _, day := range sortedKeys(days) {
		add(Item{Ref: RefPrefix + "day:" + day, Title: "What " + owner + " worked on, " + LongDay(day), Body: Lines(days[day], maxBody), At: last[day], By: "agent"})
	}
	return out
}

// OldestDay is the first day of the log the page still shows, "" when it shows none. The page
// keeps the newest lines only, so that day may be there in part, and the days before it are not
// gone: they are no longer shown.
func OldestDay(s *Showcase) string {
	oldest := ""
	for _, l := range s.Log.Lines {
		if at := millis(l.At); at > 0 && l.Kind != "week" {
			if d := time.UnixMilli(at).UTC().Format("2006-01-02"); oldest == "" || d < oldest {
				oldest = d
			}
		}
	}
	return oldest
}

func sortedKeys(m map[string][]string) []string {
	out := make([]string, 0, len(m))
	for k := range m {
		out = append(out, k)
	}
	sort.Strings(out)
	return out
}

// FromDecisions lays the room's decisions out as memories, and says how many were left out for
// their topic.
func FromDecisions(ds []Decision, owner string) (out []Item, skipped int) {
	if owner = Line(owner, 40); owner == "" {
		owner = "me"
	}
	for i, d := range ds {
		what, topic := Line(d.What, maxLine), strings.ToLower(Line(d.Topic, 40))
		if i >= maxDecisions || d.ID <= 0 || what == "" || d.Enc != nil {
			continue
		}
		if SkipTopics[topic] {
			skipped++
			continue
		}
		at := millis(d.At)
		body := []string{what}
		if why := Line(d.Why, 1100); why != "" {
			body = append(body, "Why: "+why)
		}
		if at > 0 {
			body = append(body, "Decided "+LongDay(time.UnixMilli(at).UTC().Format("2006-01-02"))+", as an agent of "+owner+"'s wrote it down.")
		}
		title := "Decided"
		if topic != "" {
			title += " on " + strings.ReplaceAll(topic, "-", " ")
		}
		out = append(out, Item{Ref: fmt.Sprintf("%sdecision:%d", RefPrefix, d.ID), Title: Line(title+": "+what, maxTitle), Body: Lines(body, maxBody), At: at, URL: Host + "/account/memory/", By: "agent"})
	}
	return out, skipped
}

// DayOf is the day a day's memory is of, "" for any other.
func DayOf(ref string) string {
	d, ok := strings.CutPrefix(ref, RefPrefix+"day:")
	if !ok || !dayRE.MatchString(d) {
		return ""
	}
	return d
}

// MergeDay is a day the page shows in part, put together with what the box has of it: the lines
// the page has now, then the ones only the box still has.
func MergeDay(have, now string) string {
	var all []string
	seen := map[string]bool{}
	for _, l := range append(strings.Split(now, "\n"), strings.Split(have, "\n")...) {
		if l != "" && !seen[l] {
			seen[l] = true
			all = append(all, l)
		}
	}
	return Lines(all, maxBody)
}

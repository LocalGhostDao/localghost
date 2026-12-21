// Package commits reads the person's public commits on GitHub into memories: what they committed
// each day, and the public repositories they are at work in. It is the second source of what they
// work on, beside internal/anchor, whose rules it keeps: what is read is data, parsed as JSON,
// put on one line, clipped and laid out by code; no model reads it on the way in.
//
// WHAT IS SENT. One address on one host, with no key: GitHub's public commit search, by the
// account's name and a date. It knows public repositories only, and their default branch: work on
// a branch shows once it is merged. A commit's message and repository are kept, never the
// address its author signed it with.
package commits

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

	"github.com/LocalGhostDao/localghost/server/internal/anchor"
)

const (
	RefPrefix = "github:" // every memory made here has a source_ref that begins so
	PerPage   = 100
	MaxPages  = 5 // a page of a hundred is under a megabyte

	maxSubject  = 120
	maxSubjects = 12 // of one repository in one day
	maxRepos    = 30
	maxBody     = 2400
)

var (
	userRE = regexp.MustCompile(`^[A-Za-z0-9](?:[A-Za-z0-9-]{0,37}[A-Za-z0-9])?$`)
	repoRE = regexp.MustCompile(`^[A-Za-z0-9-]{1,39}/[A-Za-z0-9._-]{1,100}$`)
	dayRE  = regexp.MustCompile(`^\d{4}-\d{2}-\d{2}$`)
)

// ValidUser is whether a name can be an account's: it goes into a search.
func ValidUser(s string) bool { return userRE.MatchString(s) && !strings.Contains(s, "--") }

// SearchURL is one page of the public commits user has authored since then, the newest first.
func SearchURL(user string, since time.Time, page int) string {
	q := url.Values{}
	q.Set("q", "author:"+user+" author-date:>="+since.UTC().Format("2006-01-02T15:04:05Z"))
	q.Set("sort", "author-date")
	q.Set("order", "desc")
	q.Set("per_page", strconv.Itoa(PerPage))
	q.Set("page", strconv.Itoa(page))
	return "https://api.github.com/search/commits?" + q.Encode()
}

// Commit is the part of one that is read.
type Commit struct {
	SHA     string
	Repo    string // owner/name
	About   string // the repository's own description
	Subject string // the first line, or a merged pull request's title
	Merged  bool   // it merged a pull request
	At      time.Time
}

// ErrPartial is GitHub saying it ran out of time and answered with a part: not a list to believe.
var ErrPartial = errors.New("GitHub answered with only a part of the list, tried again later")

// Parse reads one page: its commits, how many the page held, and how many there are in all.
func Parse(body string) (cs []Commit, held, total int, err error) {
	var p struct {
		Total      *int `json:"total_count"`
		Incomplete bool `json:"incomplete_results"`
		Items      []struct {
			SHA    string `json:"sha"`
			Commit struct {
				Message string `json:"message"`
				Author  struct {
					Date string `json:"date"`
				} `json:"author"`
			} `json:"commit"`
			Repository struct {
				FullName    string `json:"full_name"`
				Description string `json:"description"`
				Private     bool   `json:"private"`
			} `json:"repository"`
		} `json:"items"`
	}
	if json.Unmarshal([]byte(body), &p) != nil || p.Total == nil {
		return nil, 0, 0, errors.New("GitHub's answer could not be read")
	}
	if p.Incomplete {
		return nil, 0, 0, ErrPartial
	}
	for _, it := range p.Items {
		at, terr := time.Parse(time.RFC3339, it.Commit.Author.Date)
		subject, merged := subjectOf(it.Commit.Message)
		if terr != nil || subject == "" || it.Repository.Private || !repoRE.MatchString(it.Repository.FullName) {
			continue
		}
		cs = append(cs, Commit{SHA: it.SHA, Repo: it.Repository.FullName, About: anchor.Line(it.Repository.Description, 200), Subject: subject, Merged: merged, At: at})
	}
	return cs, len(p.Items), *p.Total, nil
}

// subjectOf is what a commit did, in its author's words: the first line, or for a merged pull
// request its title, which GitHub puts under the merge's own line. "" for a merge that says
// nothing of its own (a branch brought up to date).
func subjectOf(msg string) (subject string, merged bool) {
	first, rest, _ := strings.Cut(strings.TrimSpace(msg), "\n")
	if strings.HasPrefix(first, "Merge pull request #") {
		title, _, _ := strings.Cut(strings.TrimSpace(rest), "\n")
		return anchor.Line(title, maxSubject), true
	}
	if strings.HasPrefix(first, "Merge branch ") || strings.HasPrefix(first, "Merge remote-tracking ") {
		return "", false
	}
	return anchor.Line(first, maxSubject), false
}

// Items lays the commits out as memories: one for each day that has some, in the person's own
// zone, and one for the repositories. A commit that is in two repositories (a fork, a copy) is
// told once, where it was seen first. A title appears once: a pull request's own commit and its
// merge often share it.
func Items(cs []Commit, user, owner string, loc *time.Location) []anchor.Item {
	if owner = anchor.Line(owner, 40); owner == "" {
		owner = user
	}
	page := "https://github.com/" + user
	type repo struct {
		name, about string
		last        time.Time
	}
	repos := map[string]*repo{}
	type dayT struct {
		last  time.Time
		order []string
		by    map[string][]Commit
	}
	days := map[string]*dayT{}
	sorted := append([]Commit(nil), cs...)
	sort.SliceStable(sorted, func(i, j int) bool { return sorted[i].At.Before(sorted[j].At) }) // a day reads in its order
	seen := map[string]bool{}
	for _, c := range sorted {
		if c.SHA != "" && seen[c.SHA] {
			continue
		}
		seen[c.SHA] = true
		r := repos[c.Repo]
		if r == nil {
			r = &repo{name: c.Repo}
			repos[c.Repo] = r
		}
		r.about, r.last = c.About, c.At
		day := c.At.In(loc).Format("2006-01-02")
		d := days[day]
		if d == nil {
			d = &dayT{by: map[string][]Commit{}}
			days[day] = d
		}
		if d.by[c.Repo] == nil {
			d.order = append(d.order, c.Repo)
		}
		d.by[c.Repo], d.last = append(d.by[c.Repo], c), c.At
	}
	var out []anchor.Item
	names := make([]string, 0, len(days))
	for day := range days {
		names = append(names, day)
	}
	sort.Strings(names)
	for _, day := range names {
		d := days[day]
		var ls []string
		for _, r := range d.order {
			ls = append(ls, r+": "+subjects(d.by[r]))
		}
		out = append(out, anchor.Item{Ref: RefPrefix + "day:" + day, Title: "What " + owner + " committed on " + anchor.LongDay(day),
			Body: anchor.Lines(ls, maxBody), At: d.last.UnixMilli(), URL: page, By: "person"})
	}
	if len(repos) > 0 {
		all := make([]*repo, 0, len(repos))
		for _, r := range repos {
			all = append(all, r)
		}
		sort.Slice(all, func(i, j int) bool {
			if !all[i].last.Equal(all[j].last) {
				return all[i].last.After(all[j].last)
			}
			return all[i].name < all[j].name
		})
		var ls []string
		for i, r := range all {
			if i >= maxRepos {
				break
			}
			l := r.name
			if r.about != "" {
				l += ": " + r.about
			}
			ls = append(ls, l+" (last commit "+anchor.LongDay(r.last.In(loc).Format("2006-01-02"))+")")
		}
		out = append(out, anchor.Item{Ref: RefPrefix + "repos", Title: "The public repositories " + owner + " is at work in",
			Body: anchor.Lines(ls, maxBody), At: all[0].last.UnixMilli(), URL: page, By: "person"})
	}
	return out
}

// subjects is one repository's day on one line: what was done, the merges said to be merges.
func subjects(cs []Commit) string {
	var ls []string
	at := map[string]int{}
	for _, c := range cs {
		l := c.Subject
		if c.Merged {
			l += " (merged)"
		}
		key := strings.ToLower(c.Subject)
		if i, ok := at[key]; ok {
			if c.Merged {
				ls[i] = l
			}
			continue
		}
		at[key] = len(ls)
		ls = append(ls, l)
	}
	more := ""
	if n := len(ls) - maxSubjects; n > 0 {
		ls, more = ls[:maxSubjects], fmt.Sprintf(" · and %d more", n)
	}
	return strings.Join(ls, " · ") + more
}

// DayOf is the day a day's memory is of, "" for any other.
func DayOf(ref string) string {
	d, ok := strings.CutPrefix(ref, RefPrefix+"day:")
	if !ok || !dayRE.MatchString(d) {
		return ""
	}
	return d
}

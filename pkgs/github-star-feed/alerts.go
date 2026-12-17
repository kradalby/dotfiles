package main

import (
	"io"

	"github.com/kradalby/kra/promrules"
)

var lastSuccess = `github_star_feed_last_success_timestamp_seconds{` + promrules.Job + `}`

var alertRules = []promrules.Rule{
	{
		// GitHub's feed holds only hours of activity, so a long outage
		// loses stars for good. The gauge is 0 until the first success.
		Alert:  "GithubStarFeedStale",
		Expr:   `time() - ` + lastSuccess + ` > 3600 or absent(` + lastSuccess + `)`,
		For:    "15m",
		Labels: promrules.Severity("warning"),
		Annotations: promrules.About("github-star-feed cannot read the GitHub feed",
			"No successful poll of the GitHub private feed for over an hour; stars older than the feed's window are lost. "+
				"A 401 means the token is revoked: replace the URL in secrets/github-star-feed.age. journalctl -u github-star-feed says why."),
	},
}

func writeAlerts(w io.Writer, scrapeJob string) error {
	return promrules.Write(w, promrules.Bind("github-star-feed", scrapeJob, alertRules))
}

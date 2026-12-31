/* Picking the weekly sync post out of a Flarum discussions reply, and turning it into markup. */
using SolSM;
using SolSM.Test;

const string REPLY = """{
  "data": [
    {"type":"discussions","id":"13170","attributes":{"title":"Help: wifi after update","slug":"13170-help-wifi-after-update",
      "createdAt":"2026-11-28T10:00:00+00:00","isSticky":false},
      "relationships":{"firstPost":{"data":{"type":"posts","id":"900"}}}},
    {"type":"discussions","id":"13168","attributes":{"title":"Week  48, 2026","slug":"13168-week-48-2026",
      "createdAt":"2026-11-27T21:30:00+00:00","isSticky":true},
      "relationships":{"firstPost":{"data":{"type":"posts","id":"901"}}}},
    {"type":"discussions","id":"13101","attributes":{"title":"Week 47 2026","slug":"13101-week-47-2026",
      "createdAt":"2026-11-20T21:30:00+00:00","isSticky":false},
      "relationships":{"firstPost":{"data":{"type":"posts","id":"902"}}}}
  ],
  "included": [
    {"type":"posts","id":"901","attributes":{"contentHtml":"<p>The weekly sync is out &amp; it is big.</p><h2>Highlights</h2><ul><li>Mesa 25.3</li><li>Linux 6.20</li></ul>"}},
    {"type":"posts","id":"902","attributes":{"contentHtml":"<p>Last week.</p>"}}
  ]
}""";

/* Pango markup is XML, so a GLib markup parser checks it's well-formed. */
bool well_formed (string markup) {
    MarkupParser p = {};
    var ctx = new MarkupParseContext (p, 0, null, null);
    try { return ctx.parse ("<markup>" + markup + "</markup>", -1) && ctx.end_parse (); }
    catch (MarkupError e) { print ("    %s\n", e.message); return false; }
}

int main (string[] args) {
    check (SyncNotes.is_sync_title ("Week 48 2026"), "plain title");
    check (SyncNotes.is_sync_title ("Sync update: week 3, 2027"), "other wording");
    check (!SyncNotes.is_sync_title ("Help: wifi after update"), "not a sync post");
    check (!SyncNotes.is_sync_title ("Weekend plans 2026"), "no week number");

    var n = SyncNotes.parse (REPLY);
    check (n != null, "found one");
    check (n.title == "Week 48, 2026" && n.sticky, "the pinned one wins, title tidied: " + n.title);
    check (n.url == "https://discuss.getsol.us/d/13168-week-48-2026", "forum link: " + n.url);
    check (n.excerpt.has_prefix ("The weekly sync is out & it is big.") && "• Mesa 25.3" in n.excerpt,
           "excerpt as text: " + n.excerpt);
    check ("Linux 6.20" in n.full_text && "Highlights" in n.full_text, "full text for Show more");
    check (n.is_current (new DateTime.from_iso8601 ("2026-11-28T12:00:00Z", null)), "current the day after");
    check (!n.is_current (new DateTime.from_iso8601 ("2026-12-12T12:00:00Z", null)), "stale two weeks later");

    check (SyncNotes.parse ("{\"data\":[]}") == null, "nothing found");

    // Without included posts, Flarum's own firstPostExcerpt is used.
    var bare = SyncNotes.parse ("""{"data":[{"type":"discussions","id":"13168","attributes":{"title":"Week  48, 2026",
        "slug":"13168-week-48-2026","createdAt":"2026-11-27T23:56:37+00:00","isSticky":true,
        "firstPostExcerpt":"Hi everyone. We have a cornucopia of updates for you this week!"}}]}""");
    check (bare != null && bare.excerpt.has_prefix ("Hi everyone."), "excerpt from firstPostExcerpt");
    check (SyncNotes.parse ("not json") == null, "garbage");
    var long_html = "<p>" + string.nfill (500, 'a').replace ("aaaaa", "aaaa ") + "</p>";
    check (SyncNotes.excerpt_of (long_html).has_suffix ("…"), "long posts are cut");

    // Markup from small pieces.
    var m = SyncNotes.markup_of ("<p>A &amp; B <strong>bold</strong></p><h2>Head</h2><p>x</p><ul><li><p>one</p></li><li>two</li></ul>");
    check (m == "A &amp; B <b>bold</b>\n\n<b>Head</b>\nx\n\n• one\n• two", "markup: " + m);
    m = SyncNotes.markup_of ("<p><a href=\"/d/1-x\">a <em>b</em></a> <a href=\"javascript:x\">c</a></p><ol><li>x</li><li>y</li></ol>");
    check (m == "<a href=\"https://discuss.getsol.us/d/1-x\">a <i>b</i></a> c\n\n1. x\n2. y", "links and numbers: " + m);
    m = SyncNotes.markup_of ("<p><b>open <i>never closed</p><p>next</b> &lt;tag&gt; &#8217; &#x2014;</p>");
    check (well_formed (m) && "&lt;tag&gt; \u2019 \u2014" in m, "broken html still gives valid markup: " + m);
    // The Solus blog: typographic entities, and links ending in an inline SVG icon.
    m = SyncNotes.markup_of ("<p>It&rsquo;s &ldquo;sync&rdquo; day</p>", 0, "https://getsol.us");
    check (m == "It\u2019s \u201Csync\u201D day", "quotes decoded: " + m);
    m = SyncNotes.markup_of ("<p>now at <a href=\"https://k.org/7.3.8\">7.3.8 <svg class=\"x\"><path d=\"M1\"/></svg></a>, and <b>LTS</b> at <a href=\"/x\">6.18 <svg/></a>.</p>",
                             0, "https://getsol.us");
    check (m == "now at <a href=\"https://k.org/7.3.8\">7.3.8</a>, and <b>LTS</b> at <a href=\"https://getsol.us/x\">6.18</a>.",
           "no space or icon at the end of a link: " + m);
    m = SyncNotes.markup_of ("<p>a <a href=\"https://x.org\">link</a> <a href=\"https://y.org\">two</a> end</p>");
    check (m == "a <a href=\"https://x.org\">link</a> <a href=\"https://y.org\">two</a> end", "spaces between links kept: " + m);

    // A real post: Week 49, 2026 Updates.
    string html;
    try { FileUtils.get_contents (args[1], out html); } catch (Error e) { html = ""; }
    check (html != "", "real post read");
    var full = SyncNotes.markup_of (html);
    var ex = SyncNotes.markup_of (html, 300);
    check (well_formed (full), "real post: valid markup");
    check (well_formed (ex), "real post: valid excerpt");
    check (full.has_prefix ("<a href=\"https://getsol.us/2026/12/week-49-2026-updates/\">Original article</a>"), "starts with the article link");
    check ("<b>Security updates</b>" in full, "headings bold");
    check ("• bluez was updated to 5.88-67 (<a href=\"https://github.com/getsolus/packages/commit/" in full, "list item with link");
    check ("We\u2019re" in full, "UTF-8 kept");
    check (ex.has_suffix (" …") && ex.char_count () < 400, "excerpt cut: " + ex);
    check (SyncNotes.text_of (html).has_prefix ("Original article\nHeya folks!"), "plain text");

    // The blog's feed: the newest item, the whole post, and the forum thread of the same week.
    check (n.links.length == 1 && n.links[0].url == n.url, "forum post links to itself");
    var feed = """<?xml version="1.0" encoding="utf-8"?><rss version="2.0" xmlns:atom="http://www.w3.org/2005/Atom"><channel>
      <title>Sync Updates on Solus</title><link>https://getsol.us/syncnotes/</link>
      <item><title>Week 48, 2026 Updates</title><link>https://getsol.us/2026/11/week-48-2026-updates/</link>
        <pubDate>Fri, 27 Nov 2026 00:00:00 +0000</pubDate><guid>https://getsol.us/2026/11/week-48-2026-updates/</guid>
        <description>%s</description></item>
      <item><title>Week 47, 2026 Updates</title><link>https://getsol.us/2026/11/week-47-2026-updates/</link>
        <pubDate>Fri, 20 Nov 2026 00:00:00 +0000</pubDate><description>&lt;p&gt;older&lt;/p&gt;</description></item>
    </channel></rss>""".printf (Markup.escape_text (html));
    var b = SyncNotes.from_replies (feed, REPLY);
    check (b != null && b.title == "Week 48, 2026 Updates", "blog post read: " + (b != null ? b.title : "null"));
    check (b.links.length == 2 && b.links[0].url == "https://getsol.us/2026/11/week-48-2026-updates/"
           && b.links[1].url == "https://discuss.getsol.us/d/13168-week-48-2026", "links to the post and the forum thread of week 48");
    check (b.created != null && b.created.get_day_of_month () == 27 && b.is_current (new DateTime.from_iso8601 ("2026-11-28T12:00:00Z", null)),
           "pubDate read");
    check (well_formed (b.markup) && "<b>Security updates</b>" in b.markup, "post as markup");
    var no_thread = SyncNotes.from_replies (feed.replace ("Week 48", "Week 50"), REPLY);
    check (no_thread.links[1].url == SyncNotes.FORUM, "no thread for that week: the forum itself");
    // The last post of 2026 had no week in its title.
    const string YEAR_END = """{ "data": [
      { "type": "discussions", "id": "13260", "attributes": { "title": "Problem after last update of 2026", "slug": "13260-problem" } },
      { "type": "discussions", "id": "13240", "attributes": { "title": "Week 52, 2026 Updates", "slug": "13240-week-52-2026-updates" } },
      { "type": "discussions", "id": "13254", "attributes": { "title": "Last update of 2026", "slug": "13254-last-update-of-2026" } } ] }""";
    var year_end = SyncNotes.from_replies (feed.replace ("Week 48, 2026 Updates", "Last Update of 2026"), YEAR_END);
    check (year_end.links[1].url == "https://discuss.getsol.us/d/13254-last-update-of-2026",
           "without a week, the thread of the same title: " + year_end.links[1].url);
    // The forum's tag tells, whatever the title is.
    const string TAGGED = """{ "data": [
      { "type": "discussions", "id": "5", "attributes": { "title": "Week 48, 2026 broke my wifi", "slug": "5-wifi", "createdAt": "2026-11-27T20:00:00+00:00" },
        "relationships": { "tags": { "data": [ { "type": "tags", "id": "9" } ] } } },
      { "type": "discussions", "id": "4", "attributes": { "title": "An early sync", "slug": "4-early", "createdAt": "2026-11-27T21:00:00+00:00" },
        "relationships": { "tags": { "data": [ { "type": "tags", "id": "2" }, { "type": "tags", "id": "7" } ] } } },
      { "type": "discussions", "id": "3", "attributes": { "title": "Week 47, 2026", "slug": "3-week-47", "createdAt": "2026-11-20T21:00:00+00:00" },
        "relationships": { "tags": { "data": [ { "type": "tags", "id": "7" } ] } } } ],
      "included": [ { "type": "tags", "id": "2", "attributes": { "name": "Announcements" } },
        { "type": "tags", "id": "7", "attributes": { "name": "Sync Updates" } }, { "type": "tags", "id": "9", "attributes": { "name": "Support" } } ] }""";
    var odd = SyncNotes.from_replies (feed.replace ("Week 48, 2026 Updates", "Happy birthday Solus"), TAGGED);
    check (odd.links[1].url.has_suffix ("/d/4-early"), "other titles: the tagged thread from the same days: " + odd.links[1].url);
    check (SyncNotes.from_replies (feed, TAGGED.replace ("An early sync", "Week 48, 2026")).links[1].url.has_suffix ("/d/4-early"),
           "the tagged thread before somebody's question about that week");
    check (SyncNotes.from_replies (feed.replace ("Week 48, 2026 Updates", "Week 47, 2026 Updates"), TAGGED).links[1].url.has_suffix ("/d/3-week-47"),
           "the week before a thread that is only close in time");
    check (SyncNotes.from_replies (feed.replace ("Week 48, 2026 Updates", "Other").replace ("27 Nov", "11 Dec"), TAGGED).links[1].url == SyncNotes.FORUM,
           "a tagged thread from other weeks isn't taken");
    var tagged_only = SyncNotes.parse (TAGGED.replace ("Week 48, 2026 broke my wifi", "wifi"));
    check (tagged_only != null && tagged_only.title == "An early sync", "without the blog, the tag finds a post without a week");
    check (SyncNotes.from_replies (null, REPLY).url == n.url, "without the blog, the forum post");
    check (SyncNotes.from_replies ("<rss>broken", REPLY).url == n.url, "a broken feed: the forum post");
    var d = SyncNotes.rfc822 ("Fri, 11 Dec 2026 21:30:05 +0100");
    check (d != null && d.to_utc ().get_hour () == 20 && d.get_minute () == 30, "RFC 822 dates");
    check (SyncNotes.rfc822 ("Fri, 11 Foo 2026 00:00:00 +0000") == null && SyncNotes.rfc822 ("Fri, 11 anF 2026 00:00:00 +0000") == null
           && SyncNotes.rfc822 ("") == null, "no such month");

    // Without the blog, the team's newest thread.
    const string QUESTION_FIRST = """{ "data": [
      { "type": "discussions", "id": "5", "attributes": { "title": "Week 48, 2026 broke my wifi", "slug": "5-wifi", "createdAt": "2026-11-28T20:00:00+00:00" } },
      { "type": "discussions", "id": "4", "attributes": { "title": "Week 48, 2026", "slug": "4-w48", "createdAt": "2026-11-27T21:00:00+00:00" },
        "relationships": { "tags": { "data": [ { "type": "tags", "id": "7" } ] } } },
      { "type": "discussions", "id": "1", "attributes": { "title": "Week 40, 2026", "slug": "1-w40", "createdAt": "2026-10-02T20:00:00+00:00", "isSticky": true } } ],
      "included": [ { "type": "tags", "id": "7", "attributes": { "name": "Sync Updates" } } ] }""";
    check (SyncNotes.parse (QUESTION_FIRST).url.has_suffix ("/d/4-w48"), "not a newer question, nor an old pinned post");

    // The forum has the next sync's post before the blog does.
    var older = feed.replace ("Week 48", "Week 47").replace ("27 Nov", "20 Nov");
    var ahead = SyncNotes.from_replies (older, QUESTION_FIRST);
    check (ahead.title == "Week 48, 2026" && ahead.links.length == 1 && ahead.links[0].url.has_suffix ("/d/4-w48"),
           "the forum's newer post: " + ahead.title);
    check (SyncNotes.from_replies (older, QUESTION_FIRST.replace ("\"id\": \"7\", \"attributes\"", "\"id\": \"8\", \"attributes\"")).title == "Week 47, 2026 Updates",
           "but not a user's thread");

    // Replies that aren't as documented are skipped without a GLib critical, which ends the test.
    Log.set_always_fatal (LogLevelFlags.LEVEL_CRITICAL | LogLevelFlags.LEVEL_ERROR);
    const string AT = "\"attributes\":{\"title\":\"Week 48 2026\"}";
    foreach (var j in new string[] { "", "[]", "{}", "{\"data\":null}", "{\"data\":{}}", "{\"data\":[1,null,[]]}", "{\"data\":[{\"id\":\"1\"}]}",
        "{\"data\":[],\"included\":{}}", "{\"data\":[],\"included\":[7,null,{}]}", "{\"data\":[{\"id\":\"1\",\"attributes\":[]}]}",
        "{\"data\":[{\"id\":{},%s}]}".printf (AT) })
        check (SyncNotes.parse (j) == null, "odd reply: " + j);
    foreach (var rel in new string[] { "null", "[]", "{\"firstPost\":null,\"tags\":null}", "{\"firstPost\":{\"data\":null},\"tags\":{\"data\":{}}}",
                                       "{\"firstPost\":{\"data\":[]},\"tags\":{\"data\":[null,3]}}" })
        check (SyncNotes.parse ("{\"data\":[{\"id\":1,%s,\"relationships\":%s}]}".printf (AT, rel)).url.has_suffix ("/d/1"), "odd relationships: " + rel);
    check (SyncNotes.is_forum_reply (REPLY) && !SyncNotes.is_forum_reply ("{\"errors\":[]}") && !SyncNotes.is_forum_reply ("<html>"),
           "an error page isn't a forum reply");

    // Only the first item is read, so what comes after it doesn't matter.
    check (SyncNotes.parse_feed (feed.substring (0, feed.index_of ("</item>") + 7) + "<broken") != null, "cut off after the first post");
    check (SyncNotes.parse_feed (feed.substring (0, feed.index_of ("</description>"))) == null, "cut off in the first post");

    m = SyncNotes.markup_of ("<a href=\"//x.org/y\">x</a> <a href=\"#part\">y</a>");
    check (m == "<a href=\"https://x.org/y\">x</a> y", "an address without a scheme: " + m);
    check (SyncNotes.text_of ("<p>&amp;lt;b&amp;gt; It&rsquo;s</p>") == "&lt;b&gt; It\u2019s", "plain text is decoded once: " + SyncNotes.text_of ("<p>&amp;lt;b&amp;gt; It&rsquo;s</p>"));

    // Package lists are folded, as on the blog (its HTML since Week 52, shortened).
    const string FOLDED = """<h2 data-hextra-search-id="security-updates">Security updates<span id="security-updates"></span><a href="#security-updates" class="subheading-anchor"></a></h2>
<p>As usual.</p><details class="hx:p-2 hx:group"><summary class="hx:flex"><strong class="hx:text-lg">Packages &amp; more</strong></summary>
<div class="hx:p-2"><ul><li><strong>vim</strong> was updated to <a href="/x">9.2 <svg><path/></svg></a>.</li><li>wireshark</li></ul></div></details>
<h2>Closing</h2><p>Bye.</p>""";
    var parts = SyncNotes.parts_of (FOLDED, "https://getsol.us");
    check (parts.length == 3 && parts[0].title == "" && parts[1].title == "Packages & more" && parts[2].title == "", "text, list, text: %d".printf (parts.length));
    check (parts[0].markup == "<b>Security updates</b>\nAs usual." && parts[2].markup == "<b>Closing</b>\nBye.", "text around it: " + parts[0].markup);
    check (parts[1].markup == "• <b>vim</b> was updated to <a href=\"https://getsol.us/x\">9.2</a>.\n• wireshark", "the list, without its title: " + parts[1].markup);
    m = SyncNotes.markup_of (FOLDED);
    check (well_formed (m) && "Packages &amp; more" in m && "wireshark" in m, "in one piece it's all there: " + m);
    check (SyncNotes.parts_of (html).length == 0, "nothing to fold in older posts");
    check (SyncNotes.parts_of ("<p>a</p><details><p>b</p></details>").length == 0, "without a title: not folded");
    parts = SyncNotes.parts_of ("<details><summary>A</summary>x<details><summary>B</summary>y</details>z</details></details><details><summary>C</summary>open");
    check (parts.length == 2 && parts[0].title == "A" && "y" in parts[0].markup && "z" in parts[0].markup && parts[1].title == "C" && parts[1].markup == "open",
           "one in another, one too many closed, one never closed: %d".printf (parts.length));

    // When the next post is due, replies are asked for again sooner.
    var after = new DateTime.from_iso8601 ("2026-11-28T00:00:00Z", null);
    check (SyncNotes.reuse_for (b, after) == 3 * TimeSpan.HOUR && SyncNotes.reuse_for (null, after) == 3 * TimeSpan.HOUR
           && SyncNotes.reuse_for (b, after.add_days (6)) == 15 * TimeSpan.MINUTE, "sooner when a post is due");

    int w, y;
    check (SyncNotes.week_of ("Week 50, 2026 Updates", out w, out y) && w == 50 && y == 2026, "week and year");
    return finish ("sync-notes");
}

/*
 * The weekly sync notes, shown while Solus has updates. They come from the
 * Solus blog's sync notes feed (getsol.us/syncnotes), with a link to the
 * forum thread of the same week; if the blog can't be reached, from the
 * forum post itself (Flarum's JSON API). Replies are cached for a few hours,
 * and the last good one is used while neither can be reached.
 */
namespace SolSM {

    public class SyncNotesProvider : Object, NotesProvider {
        public string id { get { return "sync-notes"; } }
        public string title { get { return _("Weekly sync notes"); } }
        public string description { get { return _("Shows the weekly Solus update post."); } }

        /* On Solus, whichever package manager it uses. Saved replies are for tests and the demo app. */
        public bool is_available () {
            return Environment.get_os_info (OsInfoKey.ID) == "solus"
                || Environment.get_variable ("SOL_SM_SYNC_NOTES_FILE") != null;
        }

        /* The post is about the packages of that week's sync. */
        public NotesTiming timing () { return NotesTiming.WITH_SYSTEM_UPDATES; }

        public async Notes? fetch_notes (Cancellable? cancellable = null) {
            return current (yield SyncNotes.fetch (cancellable));
        }

        public Notes? saved_notes () { return current (SyncNotes.saved ()); }

        private static Notes? current (SyncNotes? n) {
            return n != null && n.is_current (new DateTime.now_utc ()) ? n : null;
        }
    }

    public class SyncNotes : Notes {
        public const string SITE = "https://getsol.us";
        public const string FEED = SITE + "/syncnotes/index.xml";
        public const string FORUM = "https://discuss.getsol.us";
        public const string API = FORUM + "/api/discussions?include=firstPost,tags&page%5Blimit%5D=25";
        /* The forum's tag for sync posts. */
        private const string TAG = "sync-updates";

        /* The post itself, on the blog or the forum. */
        public string url = "";
        public DateTime? created = null;
        public bool sticky = false;
        public bool tagged = false;

        /* Every pattern used on posts, compiled once. */
        private static Regex? space_re = null;      // runs of white space
        private static Regex? break_re = null;      // tags that end a line
        private static Regex? li_re = null;
        private static Regex? any_tag_re = null;
        private static Regex? blank_lines_re = null;
        private static Regex? inline_space_re = null;
        private static Regex? element_re = null;    // a tag or a comment, for markup_of
        private static Regex? entity_re = null;
        private static Regex? href_re = null;
        private static Regex? details_re = null;    // the start or end of a part that can be folded
        private static Regex? summary_re = null;    // its title
        private static Regex? week_re = null;       // "Week 50, 2026", in a title

        internal static void compile_patterns () {
            if (week_re != null) return;   // the last one
            try {
                space_re = new Regex ("\\s+", RegexCompileFlags.OPTIMIZE);
                break_re = new Regex ("<(br|/p|/li|/h[1-6])\\s*/?>", RegexCompileFlags.CASELESS | RegexCompileFlags.OPTIMIZE);
                li_re = new Regex ("<li[^>]*>", RegexCompileFlags.CASELESS | RegexCompileFlags.OPTIMIZE);
                any_tag_re = new Regex ("<[^>]+>", RegexCompileFlags.OPTIMIZE);
                inline_space_re = new Regex ("[ \\t]+", RegexCompileFlags.OPTIMIZE);
                blank_lines_re = new Regex ("\\n\\s*\\n+", RegexCompileFlags.OPTIMIZE);
                element_re = new Regex ("<(/?)([a-zA-Z][a-zA-Z0-9]*)([^>]*)>|<!--.*?-->",
                                        RegexCompileFlags.DOTALL | RegexCompileFlags.OPTIMIZE);
                entity_re = new Regex ("&(#[0-9]+|#[xX][0-9a-fA-F]+|[a-zA-Z]+);", RegexCompileFlags.OPTIMIZE);
                href_re = new Regex ("\\bhref\\s*=\\s*(\"([^\"]*)\"|'([^']*)')", RegexCompileFlags.CASELESS | RegexCompileFlags.OPTIMIZE);
                details_re = new Regex ("<(/?)details\\b[^>]*>", RegexCompileFlags.CASELESS | RegexCompileFlags.OPTIMIZE);
                summary_re = new Regex ("<summary\\b[^>]*>(.*?)</summary\\s*>",
                                        RegexCompileFlags.CASELESS | RegexCompileFlags.DOTALL | RegexCompileFlags.OPTIMIZE);
                week_re = new Regex ("\\bweek\\s*(\\d{1,2})\\b.*\\b(20\\d\\d)\\b", RegexCompileFlags.CASELESS | RegexCompileFlags.OPTIMIZE);
            } catch (RegexError e) {
                error ("sync notes patterns: %s", e.message);   // fixed patterns, a bug if they don't compile
            }
        }

        /* Runs of white space as one space. */
        internal static string collapse_space (string s) {
            compile_patterns ();
            try { return space_re.replace (s, -1, 0, " "); } catch (RegexError e) { return s; }
        }

        /* Matches titles like "Week 48 2026" and "Sync update - week 48 (2026)". */
        public static bool is_sync_title (string t) {
            int w, y;
            return week_of (t, out w, out y);
        }

        /* The newest sync post in a forum discussions reply. */
        public static SyncNotes? parse (string json) {
            return with_forum_link (newest (forum_posts (json)));
        }

        private static SyncNotes? with_forum_link (SyncNotes? post) {
            if (post != null) post.links.add (new NotesLink (_("Read on the Solus forum"), post.url));
            return post;
        }

        /* Anyone can name a thread after a week, but not pin it or, usually, give it the sync tag. */
        private bool from_the_team { get { return tagged || sticky; } }

        /* The team's threads go first. A pin alone doesn't make one newer, as an old one can stay pinned. */
        private static SyncNotes? newest (GenericArray<SyncNotes> posts) {
            SyncNotes? best = null;
            foreach (var p in posts) {
                if (best == null) best = p;
                else if (p.from_the_team != best.from_the_team) { if (p.from_the_team) best = p; }
                else if (p.created != null && (best.created == null || p.created.compare (best.created) > 0)) best = p;
            }
            return best;
        }

        /*
         * Every sync post in a forum discussions reply: those with the forum's
         * tag for them, named after a week, or with the given title. Whatever
         * isn't as expected is skipped, as the forum's software changes too.
         */
        public static GenericArray<SyncNotes> forum_posts (string json, string? named = null) {
            var found = new GenericArray<SyncNotes> ();
            Json.Object reply;
            try { reply = JsonUtil.parse_object (json); } catch (Error e) { return found; }

            var posts = new HashTable<string, string> (str_hash, str_equal);
            var sync_tags = new GenericSet<string> (str_hash, str_equal);
            foreach (var inc in JsonUtil.objects (reply, "included")) {
                var id = JsonUtil.str (inc, "id");
                var at = JsonUtil.object (inc, "attributes");
                switch (JsonUtil.str (inc, "type")) {
                case "posts": posts.insert (id, JsonUtil.str (at, "contentHtml")); break;
                case "tags":  if (JsonUtil.str (at, "name").down ().replace (" ", "-") == TAG) sync_tags.add (id); break;
                }
            }

            foreach (var d in JsonUtil.objects (reply, "data")) {
                var at = JsonUtil.object (d, "attributes");
                var id = JsonUtil.str (d, "id");
                var title = JsonUtil.str (at, "title");
                if (id == "" || title == "") continue;
                bool tagged = has_tag (d, sync_tags);
                if (!tagged && !is_sync_title (title) && (named == null || !same_title (title, named))) continue;
                var s = new SyncNotes ();
                s.tagged = tagged;
                s.title = collapse_space (title.strip ());
                s.excerpt = excerpt_of (JsonUtil.str (at, "firstPostExcerpt"));
                s.url = "%s/d/%s".printf (FORUM, thread_path (id, JsonUtil.str (at, "slug")));
                s.sticky = JsonUtil.boolean (at, "isSticky");
                var created = JsonUtil.str (at, "createdAt");
                if (created != "") s.created = new DateTime.from_iso8601 (created, null);
                var first = JsonUtil.object (JsonUtil.object (JsonUtil.object (d, "relationships"), "firstPost"), "data");
                var html = posts.lookup (JsonUtil.str (first, "id"));
                if (html != null && html != "") {
                    s.excerpt = excerpt_of (html);
                    s.full_text = text_of (html);
                    s.markup = markup_of (html);
                    s.parts = parts_of (html);
                    s.excerpt_markup = markup_of (html, EXCERPT_CHARS);
                }
                found.add (s);
            }
            return found;
        }

        /* "13168-week-48-2026". The slug usually starts with the id already. */
        private static string thread_path (string id, string slug) {
            if (slug == "") return id;
            if (slug == id || slug.has_prefix (id + "-")) return slug;
            return id + "-" + slug;
        }

        /* The newest post in the blog's sync notes feed (RSS 2.0, the whole post as HTML). */
        public static SyncNotes? parse_feed (string xml) {
            var r = new FeedReader ();
            try { r.parse_data (xml); } catch (Error e) {
                // Stopped after the first item, or broken: what was read decides.
            }
            string? title = r.title, link = r.link, date = r.date, html = r.html;
            if (title == null || link == null || html == null) return null;
            var s = new SyncNotes ();
            s.title = collapse_space (decode (title));
            s.url = absolute_url (link, SITE);
            if (s.url == "") s.url = SITE;
            s.created = date != null ? rfc822 (date) : null;
            s.excerpt = excerpt_of (html);
            s.full_text = text_of (html);
            s.markup = markup_of (html, 0, SITE);
            s.parts = parts_of (html, SITE);
            s.excerpt_markup = markup_of (html, EXCERPT_CHARS, SITE);
            return s;
        }

        /*
         * The notes from a blog feed reply and a forum reply, either may be
         * null: the blog post with links to it and to its forum thread, or
         * the forum post if there is no blog post or it's still the last one.
         */
        public static SyncNotes? from_replies (string? feed, string? forum) {
            var blog = feed != null ? parse_feed (feed) : null;
            if (blog == null) return forum != null ? parse (forum) : null;
            var threads = forum != null ? forum_posts (forum, blog.title) : new GenericArray<SyncNotes> ();
            var next = next_sync (blog, threads);
            if (next != null) return with_forum_link (next);
            blog.links.add (new NotesLink (_("Read on the Solus blog"), blog.url));
            var thread = thread_of (blog, threads);
            blog.links.add (new NotesLink (_("Discuss on the forum"), thread != null ? thread.url : FORUM));
            return blog;
        }

        /*
         * The team's thread about a sync after the blog post's, or null. It has to
         * be pinned or named after a week, so a question that got the tag isn't it.
         */
        private static SyncNotes? next_sync (SyncNotes blog, GenericArray<SyncNotes> threads) {
            if (blog.created == null) return null;
            var later = new GenericArray<SyncNotes> ();
            foreach (var t in threads)
                if (t.from_the_team && (t.sticky || is_sync_title (t.title)) && t.created != null
                    && t.created.difference (blog.created) >= THREAD_DAYS * TimeSpan.DAY) later.add (t);
            return newest (later);
        }

        private const int THREAD_DAYS = 3;

        /*
         * The forum thread of a blog post, or null. Titles can differ a
         * little ("Week 48, 2026" and "Week 48, 2026 Updates") or have no week
         * ("Last Update of 2026"): the same week, else the same title, else the
         * one with the sync tag from the same days. Tagged threads go first,
         * as anyone can write a title. Of several alike, the nearest in time.
         */
        private static SyncNotes? thread_of (SyncNotes blog, GenericArray<SyncNotes> threads) {
            int week, year;
            bool has_week = week_of (blog.title, out week, out year);
            SyncNotes? best = null;
            int best_rank = 0;
            TimeSpan best_gap = 0;
            foreach (var t in threads) {
                int w, y, rank = 0;
                bool other_week = false;
                if (week_of (t.title, out w, out y) && has_week) {
                    if (w == week && y == year) rank = 3;
                    else other_week = true;
                }
                TimeSpan gap = t.created != null && blog.created != null ? t.created.difference (blog.created).abs () : int64.MAX;
                if (rank == 0 && !other_week) {
                    if (same_title (t.title, blog.title)) rank = 2;
                    else if (t.tagged && gap < THREAD_DAYS * TimeSpan.DAY) rank = 1;
                }
                if (rank > 0 && t.tagged) rank += 3;
                if (rank > best_rank || (rank > 0 && rank == best_rank && gap < best_gap)) {
                    best = t;
                    best_rank = rank;
                    best_gap = gap;
                }
            }
            return best;
        }

        private static bool has_tag (Json.Object discussion, GenericSet<string> ids) {
            var tags = JsonUtil.object (JsonUtil.object (discussion, "relationships"), "tags");
            foreach (var t in JsonUtil.objects (tags, "data")) if (ids.contains (JsonUtil.str (t, "id"))) return true;
            return false;
        }

        private static bool same_title (string a, string b) {
            return collapse_space (a).strip ().casefold () == collapse_space (b).strip ().casefold ();
        }

        /* The week and year in "Week 50, 2026 Updates". */
        public static bool week_of (string title, out int week, out int year) {
            week = year = 0;
            compile_patterns ();
            MatchInfo m;
            if (!week_re.match (title, 0, out m)) return false;
            week = int.parse (m.fetch (1));
            year = int.parse (m.fetch (2));
            return true;
        }

        /* "Fri, 11 Dec 2026 00:00:00 +0000", RSS's date format. */
        public static DateTime? rfc822 (string s) {
            const string MONTHS = "JanFebMarAprMayJunJulAugSepOctNovDec";
            var t = s.contains (",") ? s.substring (s.index_of (",") + 1).strip () : s.strip ();
            var f = t.split (" ");
            if (f.length < 4) return null;
            int at = f[1].length == 3 ? MONTHS.index_of (f[1]) : -1;
            if (at < 0 || at % 3 != 0) return null;
            int mon = at / 3 + 1;
            var zone = f.length > 4 ? f[4] : "+0000";
            if (zone == "GMT" || zone == "UT" || zone == "Z") zone = "+0000";
            if (zone.length == 5) zone = zone.substring (0, 3) + ":" + zone.substring (3);
            return new DateTime.from_iso8601 ("%s-%02d-%02dT%s%s".printf (f[2], mon, int.parse (f[0]), f[3], zone), null);
        }

        /* The first paragraphs as plain text, about three lines. */
        public static string excerpt_of (string html) {
            var t = text_of (html);
            // At most 3 lines or about 320 characters.
            var lines = t.split ("\n");
            if (lines.length > 3) t = string.joinv ("\n", lines[0:3]) + " …";
            if (t.char_count () > 320) {
                var cut = t.substring (0, t.index_of_nth_char (320));
                var sp = cut.last_index_of (" ");
                t = (sp > 200 ? cut.substring (0, sp) : cut) + "…";
            }
            return t;
        }

        /* Post HTML as text, with paragraphs and list items on their own lines. */
        public static string text_of (string html) {
            compile_patterns ();
            var t = html;
            try {
                t = break_re.replace (t, -1, 0, "\n");
                t = li_re.replace (t, -1, 0, "• ");
                t = any_tag_re.replace (t, -1, 0, "");
                t = inline_space_re.replace (t, -1, 0, " ");
                t = blank_lines_re.replace (t, -1, 0, "\n");
            } catch (RegexError e) { }
            return decode (t).strip ();
        }

        const int EXCERPT_CHARS = 300;

        /*
         * Post HTML as Pango markup. Headings are bold, lists get bullets or
         * numbers, links stay links. Other tags are dropped and only their
         * text is kept. With a limit, stops after about that many characters.
         * base_url is the site the post is on, for links like "/d/123".
         */
        public static string markup_of (string html, int limit = 0, string base_url = FORUM) {
            compile_patterns ();
            var w = new MarkupWriter (limit, base_url);
            var src = html;
            MatchInfo m;
            int pos = 0;
            element_re.match (src, 0, out m);
            while (m.matches () && !w.done) {
                int start, end;
                m.fetch_pos (0, out start, out end);
                if (start > pos) w.text (decode (src.substring (pos, start - pos)));
                var name = m.fetch (2);
                if (name != null && name != "") {
                    var attrs = m.fetch (3) ?? "";
                    if (m.fetch (1) == "/") w.close (name.down ());
                    else {
                        w.open (name.down (), attrs);
                        if (attrs.strip ().has_suffix ("/")) w.close (name.down ());   // <svg ... />
                    }
                }
                pos = end;
                try { m.next (); } catch (RegexError e) { break; }
            }
            if (pos < src.length && !w.done) w.text (decode (src.substring (pos)));
            return w.finish ();
        }

        /*
         * Post HTML in pieces, where HTML's own <details> says what is folded, as
         * the package lists on the blog are. Empty if nothing is. One inside
         * another is unfolded, and so is one without a <summary>.
         */
        public static GenericArray<NotesPart> parts_of (string html, string base_url = FORUM) {
            compile_patterns ();
            var r = new GenericArray<NotesPart> ();
            MatchInfo m;
            int depth = 0, from = 0;   // from: where the current piece starts
            bool folded = false;
            details_re.match (html, 0, out m);
            while (m.matches ()) {
                int start, end;
                m.fetch_pos (0, out start, out end);
                bool closes = m.fetch (1) == "/";
                if (!closes && depth++ == 0) {
                    add_part (r, html.substring (from, start - from), false, base_url);
                    from = end;
                } else if (closes && depth > 0 && --depth == 0) {
                    folded |= add_part (r, html.substring (from, start - from), true, base_url);
                    from = end;
                }
                try { m.next (); } catch (RegexError e) { break; }
            }
            folded |= add_part (r, html.substring (from), depth > 0, base_url);
            return folded ? r : new GenericArray<NotesPart> ();
        }

        /* True if it's a part to fold. */
        private static bool add_part (GenericArray<NotesPart> parts, string html, bool details, string base_url) {
            string title = "", body = html;
            MatchInfo m;
            bool named = summary_re.match (html, 0, out m);
            if (details && named) {
                int start, end;
                m.fetch_pos (0, out start, out end);
                title = collapse_space (text_of (m.fetch (1)));
                body = html.substring (0, start) + html.substring (end);
            }
            var markup = markup_of (body, 0, base_url);
            if (markup != "") parts.add (new NotesPart (title, markup));
            return markup != "" && title != "";
        }

        /* Decodes HTML entities, named and numeric. */
        public static string decode (string s) {
            if (!("&" in s)) return s;
            compile_patterns ();
            var sb = new StringBuilder ();
            MatchInfo m;
            int pos = 0;
            entity_re.match (s, 0, out m);
            while (m.matches ()) {
                int start, end;
                m.fetch_pos (0, out start, out end);
                sb.append (s.substring (pos, start - pos));
                var c = entity (m.fetch (1));
                if (c != 0) sb.append_unichar (c);
                else sb.append (m.fetch (0));
                pos = end;
                try { m.next (); } catch (RegexError e) { break; }
            }
            sb.append (s.substring (pos));
            return sb.str;
        }

        /* The character of an entity name without & and ;, or 0. */
        private static unichar entity (string e) {
            unichar c = 0;
            if (e.has_prefix ("#x") || e.has_prefix ("#X")) c = (unichar) uint64.parse ("0x" + e.substring (2));
            else if (e.has_prefix ("#")) c = (unichar) uint64.parse (e.substring (1));
            else switch (e) {
            case "amp":    c = '&'; break;
            case "lt":     c = '<'; break;
            case "gt":     c = '>'; break;
            case "quot":   c = '"'; break;
            case "apos":   c = '\''; break;
            case "nbsp":   c = ' '; break;
            case "ndash":  c = 0x2013; break;
            case "mdash":  c = 0x2014; break;
            case "hellip": c = 0x2026; break;
            case "lsquo":  c = 0x2018; break;
            case "rsquo":  c = 0x2019; break;
            case "sbquo":  c = 0x201A; break;
            case "ldquo":  c = 0x201C; break;
            case "rdquo":  c = 0x201D; break;
            case "bdquo":  c = 0x201E; break;
            case "laquo":  c = 0x00AB; break;
            case "raquo":  c = 0x00BB; break;
            case "bull":   c = 0x2022; break;
            case "middot": c = 0x00B7; break;
            case "times":  c = 0x00D7; break;
            case "rarr":   c = 0x2192; break;
            case "larr":   c = 0x2190; break;
            case "deg":    c = 0x00B0; break;
            case "copy":   c = 0x00A9; break;
            case "reg":    c = 0x00AE; break;
            case "trade":  c = 0x2122; break;
            case "euro":   c = 0x20AC; break;
            case "shy":    c = 0x00AD; break;
            case "zwj":    c = 0x200D; break;
            }
            return c.validate () ? c : 0;
        }

        /* A link on a page of site as a whole web address, "" for anything else ("javascript:", "#part"). */
        internal static string absolute_url (string link, string site) {
            if (link.has_prefix ("https://") || link.has_prefix ("http://")) return link;
            if (link.has_prefix ("//")) return "https:" + link;
            return link.has_prefix ("/") ? site + link : "";
        }

        /* The href of a tag's attributes, decoded, or "". */
        internal static string href_of (string attrs) {
            compile_patterns ();
            MatchInfo m;
            if (!href_re.match (attrs, 0, out m)) return "";
            var v = m.fetch (2);
            if (v == null || v == "") v = m.fetch (3) ?? "";
            return decode (v);
        }

        /* Syncs are weekly; a post this old no longer belongs to the pending updates. */
        public const int CURRENT_DAYS = 10;
        /* How long a fetched reply is reused before asking again, */
        private const int CACHE_HOURS = 3;
        /* and how long once the next post is due, so new updates don't get the last week's notes for hours. */
        private const int DUE_DAYS = 5;
        private const int CACHE_MINUTES_DUE = 15;
        private const int64 MAX_SIZE = 5 * 1024 * 1024;

        /* Recent enough to belong to the pending updates. Syncs are weekly. */
        public bool is_current (DateTime now) {
            if (created == null) return sticky;
            return now.difference (created) < CURRENT_DAYS * TimeSpan.DAY;
        }

        /* Fetching. The replies are cached in ~/.cache/sol-sm */

        private static Web.CachedText? blog_reply = null;
        private static Web.CachedText? forum_reply = null;

        private static void prepare () {
            if (blog_reply != null) return;
            blog_reply = new Web.CachedText (FEED, "sync-notes.xml", "application/rss+xml", MAX_SIZE, (t) => parse_feed (t) != null);
            forum_reply = new Web.CachedText (API, "sync-notes.json", "application/vnd.api+json", MAX_SIZE, is_forum_reply);
        }

        /* Tests and the mock app use saved replies, and nothing else. */
        private static bool fixed (out SyncNotes? notes) {
            var forum = Environment.get_variable ("SOL_SM_SYNC_NOTES_FILE");
            var feed = Environment.get_variable ("SOL_SM_SYNC_FEED_FILE");
            notes = from_replies (read_file (feed), read_file (forum));
            return forum != null || feed != null;
        }

        /* The notes from the kept replies, however old, or null. */
        public static SyncNotes? saved () {
            SyncNotes? notes;
            if (fixed (out notes)) return notes;
            prepare ();
            return from_replies (blog_reply.saved (), forum_reply.saved ());
        }

        public static async SyncNotes? fetch (Cancellable? c = null) {
            SyncNotes? notes;
            if (fixed (out notes)) return notes;
            prepare ();
            var last = blog_reply.saved ();
            var max_age = reuse_for (last != null ? parse_feed (last) : null, new DateTime.now_utc ());

            // Both at once, so one that doesn't answer doesn't hold back the other.
            string? forum = null;
            bool forum_done = false, waiting = false;
            forum_reply.fetch.begin (max_age, c, (o, res) => {
                forum = forum_reply.fetch.end (res);
                forum_done = true;
                if (waiting) fetch.callback ();
            });
            var feed = yield blog_reply.fetch (max_age, c);
            if (!forum_done) {
                waiting = true;
                yield;
            }
            return from_replies (feed, forum);
        }

        /* How long replies are reused when this is the last known post. */
        public static TimeSpan reuse_for (SyncNotes? last, DateTime now) {
            bool due = last != null && last.created != null && now.difference (last.created) >= DUE_DAYS * TimeSpan.DAY;
            return due ? CACHE_MINUTES_DUE * TimeSpan.MINUTE : CACHE_HOURS * TimeSpan.HOUR;
        }

        /* A list of discussions, with or without a sync post, and not an error. */
        public static bool is_forum_reply (string text) {
            try {
                var o = JsonUtil.parse_object (text);
                return o.has_member ("data") && o.get_member ("data").get_node_type () == Json.NodeType.ARRAY;
            } catch (Error e) { return false; }
        }

        private static string? read_file (string? path) {
            if (path == null) return null;
            try { string data; FileUtils.get_contents (path, out data); return data; } catch (Error e) { return null; }
        }
    }

    /* The first <item> of an RSS 2.0 feed. The rest, every post of the year, isn't read. */
    internal class FeedReader : XmlReader {
        public string? title = null;
        public string? link = null;
        public string? date = null;
        public string? html = null;

        protected override void start (string el, string[] names, string[] values) {}

        protected override void end (string el) throws MarkupError {
            if (el == "item") throw new MarkupError.PARSE ("the first item is read");   // the way to stop GMarkup
            if (parent () != "item") return;
            switch (el) {
            case "title": title = text (); break;
            case "link": link = text (); break;
            case "pubDate": date = text (); break;
            case "description": html = text (); break;
            }
        }
    }

    /*
     * Writes Pango markup for markup_of (). Every line break closes the open
     * tags and the next text opens them again, so each line is valid on its own.
     */
    private class MarkupWriter {
        private class Open {
            public string tag;
            public string open;
            public string close;
            public bool written = false;
            public Open (string tag, string open, string close) { this.tag = tag; this.open = open; this.close = close; }
        }

        public bool done = false;
        private StringBuilder sb = new StringBuilder ();
        private GenericArray<Open> stack = new GenericArray<Open> ();
        private int[] lists = {};       // 0 for a bullet list, else the next number
        private int breaks = 0;         // pending line breaks
        private bool line_start = true;
        private bool tight = false;     // no blank line right after a heading
        private bool bullet = false;    // a bullet was just written, so a <p> inside it adds no break
        private int skip = 0;           // inside script, style or svg (icons)
        private bool space = false;     // a space ended the last text; written before more text
        private int pre = 0;
        private int limit;
        private int written = 0;

        private string base_url;
        public MarkupWriter (int limit, string base_url) { this.limit = limit; this.base_url = base_url; }

        private void brk (int n) {
            space = false;
            if (bullet) return;
            if (tight && n > 1) n = 1;
            if (n > breaks) breaks = n;
            line_start = true;
        }

        private void push (string tag, string open, string close) { stack.add (new Open (tag, open, close)); }

        /* Writes pending breaks and the tags that aren't written yet. */
        private void flush () {
            if (breaks > 0 && sb.len > 0) {
                for (int i = (int) stack.length - 1; i >= 0; i--)
                    if (stack[i].written) { sb.append (stack[i].close); stack[i].written = false; }
                sb.append (breaks > 1 ? "\n\n" : "\n");
            }
            breaks = 0;
            for (uint i = 0; i < stack.length; i++) {
                var o = stack[i];
                if (!o.written && o.open != "") { sb.append (o.open); o.written = true; }
            }
        }

        private void raw_text (string t) {
            // The space held back from the last text goes before any tag opened since.
            if (space && breaks == 0 && sb.len > 0 && !line_start) { sb.append_c (' '); written++; }
            space = false;
            flush ();
            if (limit > 0 && written + t.char_count () > limit) {
                int room = int.max (limit - written, 0);
                var cut = t.substring (0, t.index_of_nth_char (room));
                var sp = cut.last_index_of (" ");
                if (sp > room / 2) cut = cut.substring (0, sp);
                sb.append (Markup.escape_text (cut.chomp ()));
                sb.append (" …");
                done = true;
                return;
            }
            sb.append (Markup.escape_text (t));
            written += t.char_count ();
            tight = false;
            bullet = false;
        }

        public void text (string s) {
            if (skip > 0 || done) return;
            if (pre > 0) {
                var lines = s.split ("\n");
                for (int i = 0; i < lines.length; i++) {
                    if (i > 0) brk (1);
                    if (lines[i] != "") { raw_text (lines[i]); line_start = false; }
                }
                return;
            }
            string t = SyncNotes.collapse_space (s);
            if (line_start) t = t.chug ();
            if (t == "") return;
            // A trailing space is held back: at the end of a link (before its icon) it is dropped.
            bool trailing = t.has_suffix (" ");
            if (trailing) t = t.chomp ();
            if (t != "") { raw_text (t); line_start = false; }
            if (trailing && !line_start) space = true;
        }

        private bool in_list () { return lists.length > 0; }

        public void open (string tag, string attrs) {
            if (done) return;
            switch (tag) {
            case "script": case "style": case "svg": skip++; return;
            case "br": brk (1); return;
            case "hr": brk (2); return;
            case "p": case "div": case "details": brk (in_list () ? 1 : 2); return;
            case "h1": case "h2": case "h3": case "h4": case "h5": case "h6": case "summary":
                tight = false;
                brk (2);
                push (tag, tag == "h1" ? "<big><b>" : "<b>", tag == "h1" ? "</b></big>" : "</b>");
                return;
            case "ul": case "ol":
                brk (in_list () ? 1 : 2);
                lists += tag == "ol" ? 1 : 0;
                return;
            case "li":
                bullet = false;
                brk (1);
                if (!in_list ()) lists += 0;
                flush ();
                var n = lists[lists.length - 1];
                var indent = string.nfill ((lists.length - 1) * 4, ' ');
                raw_text (n > 0 ? "%s%d. ".printf (indent, n) : indent + "• ");
                bullet = true;
                line_start = true;
                if (n > 0) lists[lists.length - 1] = n + 1;
                return;
            case "blockquote": brk (2); push (tag, "<i>", "</i>"); return;
            case "pre": brk (2); pre++; push (tag, "<tt>", "</tt>"); return;
            case "b": case "strong": push (tag, "<b>", "</b>"); return;
            case "i": case "em": push (tag, "<i>", "</i>"); return;
            case "code": case "kbd": push (tag, "<tt>", "</tt>"); return;
            case "s": case "del": case "strike": push (tag, "<s>", "</s>"); return;
            case "u": case "ins": push (tag, "<u>", "</u>"); return;
            case "a":
                var href = SyncNotes.absolute_url (SyncNotes.href_of (attrs), base_url);
                if (href != "")
                    push (tag, "<a href=\"%s\">".printf (Markup.escape_text (href)), "</a>");
                else push (tag, "", "");
                return;
            }
        }

        public void close (string tag) {
            if (done) return;
            switch (tag) {
            case "script": case "style": case "svg": if (skip > 0) skip--; return;
            case "a": space = false; break;
            case "p": case "div": case "details": case "blockquote": brk (in_list () ? 1 : 2); break;
            case "h1": case "h2": case "h3": case "h4": case "h5": case "h6": case "summary": brk (1); tight = true; break;
            case "ul": case "ol":
                if (lists.length > 0) lists = lists[0:lists.length - 1];
                brk (in_list () ? 1 : 2);
                return;
            case "li": brk (1); return;
            case "pre": if (pre > 0) pre--; brk (2); break;
            }
            // Close up to the matching tag, if it is open.
            int at = -1;
            for (int i = (int) stack.length - 1; i >= 0; i--) if (stack[i].tag == tag) { at = i; break; }
            if (at < 0) return;
            for (int i = (int) stack.length - 1; i >= at; i--) {
                if (stack[i].written) sb.append (stack[i].close);
                stack.remove_index (i);
            }
        }

        public string finish () {
            for (int i = (int) stack.length - 1; i >= 0; i--)
                if (stack[i].written) sb.append (stack[i].close);
            stack.remove_range (0, stack.length);
            return sb.str.strip ();
        }
    }
}

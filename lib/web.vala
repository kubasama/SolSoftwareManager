/* Downloads for things that are nice to have: icons, screenshots, news. With GIO, or curl where GIO can't. */
namespace SolSM.Web {

    /* Seconds without a byte until GIO is given up on, as it waits forever by itself. */
    private const int PATIENCE = 20;
    /* Numbers the unfinished files, so that a download given up on can't write into the next one. */
    private uint count = 0;

    /* Tells this process's unfinished files from another's, as the app and the background check share the cache. */
    private uint32 own_mark = 0;

    private uint32 mark () {
        if (own_mark == 0) own_mark = Random.next_int ();
        return own_mark;
    }

    private string unfinished (string path) {
        return "%s.%08x-%u.part".printf (path, mark (), ++count);
    }

    private enum Copied { YES, NO, STALLED, STOPPED }

    /*
     * Saves url as path and returns whether it worked. The file appears only when
     * it is whole; nothing is left behind otherwise. Empty files and files of more
     * than `largest` bytes count as failed.
     */
    public async bool download (string url, string path, int64 largest, Cancellable? c = null, string accept = "*/*") {
        if (c != null && c.is_cancelled ()) return false;
        var part = unfinished (path);
        var copied = yield copy (url, part, largest, c);
        bool ok = copied == Copied.YES;
        if ((copied == Copied.NO || copied == Copied.STALLED) && (url.has_prefix ("https://") || url.has_prefix ("http://"))) {
            part = unfinished (path);
            try {
                var r = yield Command.run ({ "curl", "-sfL", "--proto", "=http,https", "--max-time", "20",
                    "--max-filesize", largest.to_string (), "-H", "Accept: " + accept, "-o", part, "--", url }, null, c);
                ok = r.status == 0;
            } catch (Error e) {
                debug ("%s: %s", url, e.message);
            }
        }
        if (ok) {
            try {
                var file = File.new_for_path (part);
                int64 size = file.query_info (FileAttribute.STANDARD_SIZE, FileQueryInfoFlags.NONE).get_size ();
                // GIO copies the server's date too, but caches go by when a file was downloaded.
                file.set_attribute_uint64 (FileAttribute.TIME_MODIFIED, (uint64) (get_real_time () / TimeSpan.SECOND), FileQueryInfoFlags.NONE);
                if (size > 0 && size <= largest && FileUtils.rename (part, path) == 0) return true;
            } catch (Error e) {
                debug ("%s: %s", url, e.message);
            }
        }
        FileUtils.remove (part);
        return false;
    }

    /*
     * Copies with GIO. gvfs doesn't react to a cancel while a server is silent,
     * so this returns without waiting for it; the copy then ends on its own and
     * its file is removed.
     */
    private async Copied copy (string url, string part, int64 largest, Cancellable? c) {
        var result = Copied.NO;
        bool left = false;      // nobody waits for the copy any more
        var stop = new Cancellable ();
        var from = File.new_for_uri (url);
        int64 heard = get_monotonic_time ();
        from.copy_async.begin (File.new_for_path (part), FileCopyFlags.OVERWRITE, Priority.LOW, stop, (done, total) => {
            heard = get_monotonic_time ();
            if (done > largest || total > largest) stop.cancel ();
        }, (o, res) => {
            bool worked = false;
            try {
                worked = from.copy_async.end (res);
            } catch (Error e) {
                debug ("%s: %s", url, e.message);
            }
            if (left) {
                FileUtils.remove (part);
                return;
            }
            if (worked) result = Copied.YES;
            else if (stop.is_cancelled ()) result = Copied.STOPPED;   // too large
            copy.callback ();
        });
        uint watch = Timeout.add (250, () => {
            bool canceled = c != null && c.is_cancelled ();
            if (!canceled && get_monotonic_time () - heard < PATIENCE * TimeSpan.SECOND) return Source.CONTINUE;
            result = canceled ? Copied.STOPPED : Copied.STALLED;
            left = true;
            stop.cancel ();
            copy.callback ();
            return Source.CONTINUE;   // removed below
        });
        yield;
        Source.remove (watch);
        return result;
    }

    /*
     * A text from the web, kept in ~/.cache/sol-sm. Only a usable reply replaces
     * the kept one, so an error page or a lost connection doesn't cost the last
     * good reply. Asked for several times at once, it is downloaded once.
     */
    public class CachedText : Object {
        /* Whether a reply is what was asked for, and not a login or error page. */
        public delegate bool Check (string text);

        /* Seconds until a failed download is tried again. */
        private const int RETRY_AFTER = 60;

        private class Waiting {
            public SourceFunc resume;
            public Waiting (owned SourceFunc resume) { this.resume = (owned) resume; }
        }

        private string url;
        private string path;
        private string accept;
        private int64 largest;
        private Check usable;
        private bool running = false;
        private GenericArray<Waiting> waiting = new GenericArray<Waiting> ();
        private int64 failed = 0;   // monotonic, 0 if the last download worked

        public CachedText (string url, string name, string accept, int64 largest, owned Check usable) {
            this.url = url;
            this.path = Path.build_filename (Environment.get_user_cache_dir (), "sol-sm", name);
            this.accept = accept;
            this.largest = largest;
            this.usable = (owned) usable;
        }

        /* The kept reply, however old, or null. */
        public string? saved () {
            return read (path);
        }

        /* The reply, downloaded if the kept one is older than max_age. If that fails, the kept one; null if there is none. */
        public async string? fetch (TimeSpan max_age, Cancellable? c = null) {
            while (running) {
                waiting.add (new Waiting (fetch.callback));
                yield;
            }
            var kept = saved ();
            if (kept != null && is_younger (max_age)) return kept;
            if (failed != 0 && get_monotonic_time () - failed < RETRY_AFTER * TimeSpan.SECOND) return kept;

            running = true;
            DirUtils.create_with_parents (Path.get_dirname (path), 0755);
            remove_leftovers ();
            var fresh_path = "%s.new-%08x".printf (path, mark ());
            string? fresh = null;
            if (yield Web.download (url, fresh_path, largest, c, accept)) {
                fresh = read (fresh_path);
                if (fresh == null || FileUtils.rename (fresh_path, path) != 0) {
                    debug ("%s: not a usable reply", url);
                    FileUtils.remove (fresh_path);
                    fresh = null;
                }
            }
            bool canceled = c != null && c.is_cancelled ();
            failed = fresh == null && !canceled ? get_monotonic_time () : 0;
            running = false;
            var others = waiting;
            waiting = new GenericArray<Waiting> ();
            foreach (var w in others) Idle.add ((owned) w.resume);
            return fresh ?? kept;
        }

        /* Unfinished files of a process that was ended in the middle. */
        private void remove_leftovers () {
            try {
                var folder = Path.get_dirname (path);
                var dir = Dir.open (folder);
                string? name;
                while ((name = dir.read_name ()) != null) {
                    if (!name.has_prefix (Path.get_basename (path) + ".new")) continue;
                    var file = File.new_build_filename (folder, name);
                    var changed = file.query_info (FileAttribute.TIME_MODIFIED, FileQueryInfoFlags.NONE).get_modification_date_time ();
                    if (new DateTime.now_utc ().difference (changed) > TimeSpan.HOUR) FileUtils.remove (file.get_path ());
                }
            } catch (Error e) { debug ("%s: %s", path, e.message); }
        }

        /* A date in the future says nothing about the age: the clock was wrong then, or is now. */
        private bool is_younger (TimeSpan max_age) {
            try {
                var info = File.new_for_path (path).query_info (FileAttribute.TIME_MODIFIED, FileQueryInfoFlags.NONE);
                var age = new DateTime.now_utc ().difference (info.get_modification_date_time ());
                return age > -TimeSpan.MINUTE && age < max_age;
            } catch (Error e) { return false; }
        }

        private string? read (string file) {
            try {
                string text;
                FileUtils.get_contents (file, out text);
                return text.validate () && usable (text) ? text : null;
            } catch (Error e) { return null; }
        }
    }
}

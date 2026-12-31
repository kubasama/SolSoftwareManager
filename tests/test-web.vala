/* Downloads: dates, servers that stop answering, and texts that are kept. */
using SolSM;
using SolSM.Test;

string text_of (string path) {
    try { string s; FileUtils.get_contents (path, out s); return s; } catch (Error e) { return ""; }
}

void put (string path, string text) {
    try { FileUtils.set_contents (path, text); } catch (Error e) { check (false, e.message); }
}

void aged (string path, int hours) {
    var t = (uint64) (get_real_time () / TimeSpan.SECOND - hours * 3600);
    try {
        File.new_for_path (path).set_attribute_uint64 (FileAttribute.TIME_MODIFIED, t, FileQueryInfoFlags.NONE);
    } catch (Error e) { check (false, e.message); }
}

int files_in (string dir) {
    int n = 0;
    try { var d = Dir.open (dir); while (d.read_name () != null) n++; } catch (Error e) { }
    return n;
}

bool is_news (string t) { return t.has_prefix ("news"); }

/* Takes connections and never says anything. */
class SilentServer {
    private SocketService service = new SocketService ();
    private GenericArray<SocketConnection> open = new GenericArray<SocketConnection> ();
    public uint16 port = 0;
    public SilentServer () {
        service.incoming.connect ((c) => { open.add (c); return true; });
        try { port = service.add_any_inet_port (null); } catch (Error e) { check (false, e.message); }
        service.start ();
    }
}

async void run_all (string tmp) {
    // The saved file's date is when it was downloaded, not the server's.
    var there = Path.build_filename (tmp, "there"), here = Path.build_filename (tmp, "here");
    put (there, "news 1");
    aged (there, 48);
    check (yield Web.download ("file://" + there, here, 100), "downloaded");
    try {
        var date = File.new_for_path (here).query_info (FileAttribute.TIME_MODIFIED, FileQueryInfoFlags.NONE).get_modification_date_time ();
        check (new DateTime.now_utc ().difference (date).abs () < TimeSpan.MINUTE, "dated now: " + date.to_string ());
    } catch (Error e) { check (false, e.message); }

    // A server that doesn't answer, until the caller cancels.
    var silent = new SilentServer ();
    var stop = new Cancellable ();
    Timeout.add (300, () => { stop.cancel (); return Source.REMOVE; });
    var t0 = get_monotonic_time ();
    check (!yield Web.download ("http://127.0.0.1:%u/".printf (silent.port), here, 100, stop), "a silent server: no file");
    check (get_monotonic_time () - t0 < 5 * TimeSpan.SECOND, "canceled right away");
    check (text_of (here) == "news 1", "the old file stays");

    var kept = Path.build_filename (Environment.get_user_cache_dir (), "sol-sm", "news.txt");
    var news = new Web.CachedText ("file://" + there, "news.txt", "text/plain", 100, is_news);
    check (news.saved () == null, "nothing kept yet");
    check ((yield news.fetch (TimeSpan.HOUR)) == "news 1", "fetched, from a file that is two days old there");
    put (there, "news 2");
    check ((yield news.fetch (TimeSpan.HOUR)) == "news 1", "young enough: not asked for again");
    aged (kept, 2);
    check ((yield news.fetch (TimeSpan.HOUR)) == "news 2", "too old: asked for again");
    aged (kept, -5);
    put (there, "news 3");
    check ((yield news.fetch (TimeSpan.HOUR)) == "news 3", "a date in the future doesn't keep it forever");

    // An error page doesn't replace the last good reply, and isn't asked for again at once.
    aged (kept, 2);
    put (there, "<html>Log in to this network</html>");
    check ((yield news.fetch (TimeSpan.HOUR)) == "news 3" && text_of (kept) == "news 3", "not usable: the last good one");
    put (there, "news 4");
    check ((yield news.fetch (TimeSpan.HOUR)) == "news 3", "a failure isn't followed by another try at once");
    check (files_in (Path.get_dirname (kept)) == 1, "nothing left behind");

    // What an ended process left goes with the next download, what another one is writing stays.
    put (kept + ".new-1.part", "x");
    aged (kept + ".new-1.part", 2);
    put (kept + ".new-2.part", "x");
    var next = new Web.CachedText ("file://" + there, "news.txt", "text/plain", 100, is_news);
    check ((yield next.fetch (0)) == "news 4" && next.saved () == "news 4", "another process gets it anew");
    check (files_in (Path.get_dirname (kept)) == 2, "old leftovers removed");

    // Without a connection and without a kept reply.
    var none = new Web.CachedText ("file://" + Path.build_filename (tmp, "gone"), "none.txt", "text/plain", 100, is_news);
    check ((yield none.fetch (TimeSpan.HOUR)) == null, "no reply at all");

    // Several at once get the same reply.
    put (there, "news 5");
    var again = new Web.CachedText ("file://" + there, "again.txt", "text/plain", 100, is_news);
    int left = 4, right = 0;
    for (int i = 0; i < 4; i++) again.fetch.begin (TimeSpan.HOUR, null, (o, r) => {
        if (again.fetch.end (r) == "news 5") right++;
        if (--left == 0) run_all.callback ();
    });
    yield;
    check (right == 4, "asked for four times at once: %d got it".printf (right));
}

int main () {
    string tmp;
    try { tmp = DirUtils.make_tmp ("sol-sm-web-XXXXXX"); } catch (Error e) { return 1; }
    Environment.set_variable ("XDG_CACHE_HOME", tmp, true);
    var loop = new MainLoop ();
    run_all.begin (tmp, (o, r) => { run_all.end (r); loop.quit (); });
    loop.run ();
    return finish ("web");
}

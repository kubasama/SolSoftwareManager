/*
 * What removed Flatpak apps leave in ~/.var/app: their settings, accounts,
 * documents and caches. Flatpak keeps it, so an app installed again goes on
 * where it was. Nobody but the user knows if it's still wanted, so each
 * folder is chosen by hand and moved to the Trash, never deleted.
 */
namespace SolSM.Fp {

    public class LeftoverDataTask : Object, MaintenanceTask, ChoiceTask {
        private FlatpakBackend backend;
        private string[] chosen = {};
        private string? last = null;
        public LeftoverDataTask (FlatpakBackend b) { backend = b; }

        public string id { get { return "flatpak.leftover-data"; } }
        public string title { get { return _("Remove leftover Flatpak data"); } }
        public string description {
            get { return _("Settings and files of Flatpak apps that are no longer installed."); }
        }
        public string choice_note { get { return _("An app that is installed again uses its old data. Selected folders are moved to the Trash."); } }
        public string choice_action { get { return _("Move to Trash"); } }
        public TaskImpact impact { get { return TaskImpact.REVIEW; } }
        public TaskCategory category { get { return TaskCategory.FREE_SPACE; } }
        public bool needs_root { get { return false; } }

        public void choose (string[] ids) { chosen = ids; }
        public string? outcome () { return last; }

        private static File data_dir () {
            return File.new_for_path (Path.build_filename (Environment.get_home_dir (), ".var", "app"));
        }

        /*
         * Ids whose data is in use: everything installed or running, in every
         * installation, also those from /etc/flatpak/installations.d, and the
         * old ids of apps that were renamed. Throws if something can't be
         * read: its data would look left over. Blocks.
         */
        private static GenericSet<string> in_use (Cancellable? c) throws Error {
            var ids = new GenericSet<string> (str_hash, str_equal);
            var all = new GenericArray<Flatpak.Installation> ();
            foreach (var i in Flatpak.get_system_installations (c)) all.add (i);
            // libflatpak leaves out one it can't open, such as on a drive that isn't connected
            // (as root it makes a new, empty one there), and only logs a warning.
            foreach (var path in configured_installations (c)) {
                path.get_child ("repo").enumerate_children (FileAttribute.STANDARD_NAME, FileQueryInfoFlags.NONE, c);
                bool found = false;
                foreach (var i in all) found |= i.get_path ().equal (path);
                if (!found) throw new IOError.FAILED (path.get_path ());
            }
            all.add (new Flatpak.Installation.user (c));
            foreach (var i in all) {
                foreach (var r in i.list_installed_refs (c)) {
                    ids.add (r.get_name ());
                    if (r.get_kind () == Flatpak.RefKind.APP) add_old_ids (r, ids, c);
                }
                // libflatpak leaves out damaged apps without a word, so what is on the disk counts too.
                var apps = i.get_path ().get_child ("app");
                if (!apps.query_exists (c)) continue;
                var en = apps.enumerate_children (FileAttribute.STANDARD_NAME, FileQueryInfoFlags.NONE, c);
                FileInfo? f;
                while ((f = en.next_file (c)) != null) ids.add (f.get_name ());
            }
            foreach (var i in Flatpak.Instance.get_all ()) {
                var app = i.get_app ();
                if (app != null) ids.add (app);
            }
            return ids;
        }

        /* Where the system installations besides the usual one are, from Flatpak's configuration (flatpak-installation(5)). */
        private static GenericArray<File> configured_installations (Cancellable? c) throws Error {
            var r = new GenericArray<File> ();
            var dir = File.new_build_filename (Environment.get_variable ("FLATPAK_CONFIG_DIR") ?? "/etc/flatpak", "installations.d");
            if (!dir.query_exists (c)) return r;
            var en = dir.enumerate_children (FileAttribute.STANDARD_NAME, FileQueryInfoFlags.NONE, c);
            FileInfo? f;
            while ((f = en.next_file (c)) != null) {
                if (!f.get_name ().has_suffix (".conf")) continue;
                var kf = new KeyFile ();
                kf.load_from_file (dir.get_child (f.get_name ()).get_path (), KeyFileFlags.NONE);
                foreach (var g in kf.get_groups ())
                    if (g.has_prefix ("Installation ") && kf.has_key (g, "Path")) r.add (File.new_for_path (kf.get_string (g, "Path")));
            }
            return r;
        }

        /*
         * A renamed app takes over its old data at its first start; until
         * then only its "deploy" file has the old ids. libflatpak doesn't
         * tell them, and the file's format is its own business, so every
         * word in it that could be an id counts. One too many only keeps
         * a folder.
         */
        private static void add_old_ids (Flatpak.InstalledRef r, GenericSet<string> ids, Cancellable? c) throws Error {
            var data = File.new_for_path (Path.build_filename (r.get_deploy_dir (), "deploy")).load_bytes (c, null);
            var word = new StringBuilder ();
            foreach (var b in data.get_data ()) {
                char ch = (char) b;
                if (ch.isalnum () || ch == '.' || ch == '_' || ch == '-') { word.append_c (ch); continue; }
                if ("." in word.str) ids.add (word.str);
                word.truncate ();
            }
            if ("." in word.str) ids.add (word.str);
        }

        /* App ids with a folder and no app. Blocks. */
        private static GenericArray<string> leftovers (Cancellable? c) throws Error {
            var r = new GenericArray<string> ();
            var dir = data_dir ();
            if (!dir.query_exists (c)) return r;
            var used = in_use (c);
            var like_an_id = new Regex ("^[A-Za-z_][A-Za-z0-9_-]*(\\.[A-Za-z0-9_-]+)+$");
            var en = dir.enumerate_children (FileAttribute.STANDARD_NAME + "," + FileAttribute.STANDARD_TYPE,
                                             FileQueryInfoFlags.NOFOLLOW_SYMLINKS, c);
            FileInfo? info;
            while ((info = en.next_file (c)) != null) {
                // Not links: a renamed app's old folder links to the new one.
                if (info.get_file_type () != FileType.DIRECTORY) continue;
                var name = info.get_name ();
                if (like_an_id.match (name) && !used.contains (name)) r.add (name);
            }
            return r;
        }

        public async TaskEstimate estimate (Cancellable? c = null) throws Error {
            var est = new TaskEstimate ();
            est.user_data = true;
            var items = new GenericArray<TaskItem> ();
            uint64 total = 0;
            yield Async.exec (() => {
                foreach (var app in leftovers (c)) {
                    var folder = data_dir ().get_child (app);
                    uint64 bytes = 0, dirs, files;
                    try {
                        folder.measure_disk_usage (FileMeasureFlags.NONE, c, null, out bytes, out dirs, out files);
                    } catch (IOError.CANCELLED e) { throw e; } catch (Error e) { debug ("size of %s: %s", app, e.message); }
                    var item = new TaskItem (app, app, folder.get_path ());
                    item.size = bytes;
                    backend.describe_app (app, item);
                    total += bytes;
                    items.add (item);
                }
            }, c);
            items.sort ((a, b) => a.title.casefold ().collate (b.title.casefold ()));
            string[] names = {};
            foreach (var i in items) names += i.title;
            est.choices = items;
            est.items = names;
            est.reclaimable_bytes = total;
            est.summary = items.length == 0 ? _("None found")
                                            : ngettext ("From %d removed app", "From %d removed apps", items.length).printf ((int) items.length);
            return est;
        }

        public async void run (ProgressSink sink, Cancellable? c = null) throws Error {
            var ids = chosen;
            chosen = {};
            last = null;
            sink.set_phase (Phase.REMOVING);
            // Again, as an app may have been installed or started since.
            var now = yield Async.run<GenericArray<string>> (() => leftovers (c), c);
            int done = 0;
            string[] failed = {};
            for (int i = 0; i < ids.length; i++) {
                c?.set_error_if_cancelled ();
                var app = ids[i];
                sink.set_current_item (app);
                bool still = false;
                foreach (var n in now) if (n == app) still = true;
                if (!still) {
                    sink.log_line ("%s: not a leftover any more, kept".printf (app));
                } else {
                    try {
                        yield data_dir ().get_child (app).trash_async (Priority.DEFAULT, c);
                        sink.log_line ("%s: moved to the Trash".printf (app));
                        done++;
                    } catch (IOError.CANCELLED e) {
                        throw e;
                    } catch (Error e) {   // left where it is
                        sink.log_line ("[error] %s: %s".printf (app, e.message));
                        failed += app;
                    }
                }
                sink.set_counts (i + 1, ids.length);
            }
            if (failed.length > 0)
                throw new IOError.FAILED (_("Couldn't be moved to the Trash: %s").printf (string.joinv (", ", failed)));
            last = done == 0 ? _("Nothing was removed.") : _("The space is freed when the Trash is emptied.");
        }
    }
}

/* The Updates page, grouped by source. Flatpak runtimes are shown as one row. */
namespace SolSM.App {

    public class UpdatesPage : Gtk.Box {
        private unowned PageHost host;
        private Gtk.Stack states;
        private Gtk.Box list_box;        // the notes, then the groups
        private Gtk.Box groups_box;
        private Gtk.Box empty_box;       // the notes, then "Everything is up to date"
        private Gtk.Box notes_box;       // in one of the two, see place_notes
        private Gtk.Box? notes_page = null;
        private Gtk.Label summary;
        private Gtk.Button update_button;
        private Gtk.ActionBar action_bar;
        private Gtk.Revealer bar_revealer;   // ActionBar's own animation is unreliable
        private UpdateModel? model = null;
        private RowColumns cols;
        private Gtk.Button check_again;
        private Gtk.Image empty_icon;
        private Gtk.Label empty_title;
        private Gtk.Label empty_sub;
        private bool checking = false;

        public UpdatesPage (PageHost host) {
            Object (orientation: Gtk.Orientation.VERTICAL, spacing: 0);
            this.host = host;

            states = new Gtk.Stack ();
            states.transition_type = Gtk.StackTransitionType.CROSSFADE;
            states.vexpand = true;


            // Shown when there are no updates, see set_checking.
            check_again = new Gtk.Button.with_label (_("Check Again"));
            check_again.halign = Gtk.Align.CENTER;
            check_again.action_name = "win.refresh";
            var empty = new Gtk.Box (Gtk.Orientation.VERTICAL, 12);
            empty.valign = Gtk.Align.CENTER;
            empty.halign = Gtk.Align.CENTER;
            empty_icon = new Gtk.Image.from_icon_name ("emblem-ok-symbolic", Gtk.IconSize.DIALOG);
            empty_icon.pixel_size = 96;
            empty_icon.get_style_context ().add_class ("dim-label");
            empty.add (empty_icon);
            empty_title = new Gtk.Label ("");
            empty_title.get_style_context ().add_class ("sm-title");
            empty.add (empty_title);
            empty_sub = new Gtk.Label ("");
            empty_sub.get_style_context ().add_class ("dim-label");
            empty_sub.justify = Gtk.Justification.CENTER;
            empty_sub.wrap = true;
            empty_sub.max_width_chars = 50;
            empty.add (empty_sub);
            keep_last_checked ();
            empty.add (check_again);
            empty.vexpand = true;
            empty_box = new TextBox ();
            empty_box.margin = 18;
            empty_box.margin_top = 6;
            empty_box.add (empty);
            var empty_sw = new Gtk.ScrolledWindow (null, null);
            Glide.add_to (empty_sw);
            empty_sw.hscrollbar_policy = Gtk.PolicyType.NEVER;
            empty_sw.add (new Clamp (empty_box));
            states.add_named (empty_sw, "empty");
            states.add_named (new Gtk.Box (Gtk.Orientation.VERTICAL, 0), "blank");

            list_box = new TextBox ();
            list_box.margin = 18;
            list_box.margin_top = 6;
            groups_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            list_box.add (groups_box);
            notes_box = new TextBox ();
            var sw = new Gtk.ScrolledWindow (null, null);
            Glide.add_to (sw);
            sw.hscrollbar_policy = Gtk.PolicyType.NEVER;
            sw.add (new Clamp (list_box));
            states.add_named (sw, "list");

            add (states);

            action_bar = new Gtk.ActionBar ();
            summary = new Gtk.Label ("");
            summary.ellipsize = Pango.EllipsizeMode.END;
            action_bar.pack_start (summary);
            update_button = new Gtk.Button.with_label (_("Update"));
            update_button.get_style_context ().add_class ("suggested-action");
            update_button.clicked.connect (on_update);
            action_bar.pack_end (update_button);
            var none = new Gtk.Button.with_label (_("Select none"));
            none.get_style_context ().add_class ("flat");
            none.clicked.connect (() => model.set_all (false));
            action_bar.pack_end (none);
            var all = new Gtk.Button.with_label (_("Select all"));
            all.get_style_context ().add_class ("flat");
            all.clicked.connect (() => model.set_all (true));
            action_bar.pack_end (all);
            Responsive.hide_when_narrow (none);
            Responsive.hide_when_narrow (all);
            bar_revealer = new Gtk.Revealer ();
            bar_revealer.transition_type = Gtk.RevealerTransitionType.SLIDE_UP;
            bar_revealer.add (action_bar);
            add (bar_revealer);
            host.settings.notes_changed.connect (() => { if (model != null) add_notes (); });
        }

        /* Shown at startup until the data is loaded. */
        public bool holding { get; private set; default = false; }

        public void show_loading (bool checking_too) {
            holding = true;
            if (checking_too) {
                set_checking (true);
                states.visible_child_name = "empty";
            } else {
                states.visible_child_name = "blank";
            }
            bar_revealer.reveal_child = false;
        }

        public void release () {
            if (!holding) return;
            holding = false;
            show_state ();
        }

        public signal void count_changed (int n);
        /* Pending updates of backends whose installs need a current system (eopkg), by backend id. */
        private HashTable<string, int> pending = new HashTable<string, int> (str_hash, str_equal);

        public int pending_for (string backend_id) {
            return pending.contains (backend_id) ? pending.lookup (backend_id) : 0;
        }

        /* The busy bar belongs to the window. This only changes the empty state. */
        public void set_checking (bool on) {
            checking = on;
            update_empty ();
        }

        /* The empty state: checking, or up to date with the time of the last check. */
        private void update_empty () {
            if (checking) {
                empty_icon.icon_name = "software-update-available-symbolic";
                empty_title.label = _("Checking for updates…");
                empty_sub.label = "";
                empty_sub.visible = false;
                check_again.visible = false;
                return;
            }
            empty_icon.icon_name = "emblem-ok-symbolic";
            empty_title.label = _("Everything is up to date");
            empty_sub.label = last_checked ();
            empty_sub.visible = true;
            check_again.visible = true;
        }

        /* When updates were last looked for, by the app or in the background. */
        private string last_checked () {
            var last = int64.max (host.settings.last_check, Snapshot.last_background_check ());
            return last > 0 ? _("Last checked %s.").printf (Format.when (new DateTime.from_unix_local (last)))
                            : _("Not checked online yet.");
        }

        private uint clock_id = 0;
        private uint clock_seconds = 30;

        /* "just now" doesn't stay true: while the text can be seen, it's kept up to date. */
        private void keep_last_checked () {
            empty_sub.map.connect (() => {
                empty_sub.label = last_checked ();
                if (clock_id == 0) clock_id = Timeout.add_seconds (clock_seconds, () => {
                    empty_sub.label = last_checked ();
                    return Source.CONTINUE;
                });
            });
            empty_sub.unmap.connect (() => {
                if (clock_id != 0) Source.remove (clock_id);
                clock_id = 0;
            });
        }

        public async void reload () {
            var updates = yield host.registry.list_updates ();
            Snapshot.save (updates);
            show_updates (updates, true);
        }

        /* The last session's list, read-only until reload (). */
        public void show_snapshot (GenericArray<Package> updates) {
            show_updates (updates, false);
        }

        /* False while showing the last session's list. */
        private bool live = true;

        private void show_updates (GenericArray<Package> updates, bool live) {
            this.live = live;
            foreach (var c in groups_box.get_children ()) c.destroy ();
            cols = new RowColumns ();
            model = new UpdateModel (updates, host.registry.update_groups ());
            model.changed.connect (update_summary);

            foreach (var g in model.groups) groups_box.add (new UpdateSection (g, cols, host));
            groups_box.show_all ();
            add_notes ();

            count_changed (model.count ());
            pending.remove_all ();
            foreach (var g in model.groups) {
                var b = host.registry.get_backend (g.id);
                if (b != null && b.installs_need_current_system ()) pending.insert (g.id, (int) g.items.length);
            }
            show_state ();
        }

        private void show_state () {
            if (holding) return;
            if (model == null || model.groups.length == 0) {
                states.visible_child_name = "empty";
                update_empty ();
                bar_revealer.reveal_child = false;
                place_notes (empty_box);
            } else {
                states.visible_child_name = "list";
                place_notes (list_box);
                bar_revealer.reveal_child = true;
                update_summary ();
            }
        }

        /* The notes go above what the page shows: the list, or that there are no updates. */
        private void place_notes (Gtk.Box page) {
            if (notes_page != page) {
                if (notes_page != null) notes_page.remove (notes_box);
                notes_page = page;
                page.pack_start (notes_box, false, false, 0);
                page.reorder_child (notes_box, 0);
            }
            notes_box.show ();
        }

        private int notes_gen = 0;

        /* A card for each provider that has something to say now. Those already there stay, also opened with "Show more". */
        private void add_notes () {
            notes_gen++;
            var wanted = host.settings.notes_for (model, host.registry);
            foreach (var c in notes_box.get_children ()) {
                var place = c as NotesPlace;
                if (place == null || !wanted.find (place.provider)) c.destroy ();
            }
            for (int i = 0; i < wanted.length; i++) {
                NotesPlace? place = null;
                foreach (var c in notes_box.get_children ())
                    if (((NotesPlace) c).provider == wanted[i]) place = (NotesPlace) c;
                if (place == null) {
                    place = new NotesPlace (wanted[i]);
                    notes_box.add (place);
                    place.show ();
                    place.fill (wanted[i].saved_notes ());
                }
                notes_box.reorder_child (place, i);
                if (live) update_notes.begin (place, notes_gen);
            }
        }

        private async void update_notes (NotesPlace place, int gen) {
            var notes = yield place.provider.fetch_notes ();
            if (gen == notes_gen) place.fill (notes);   // else a later call does it, or the place is gone
        }

        private void update_summary () {
            var sel = model.selected_packages ();
            uint64 size = 0;
            bool reboot = false, unknown = false, maximum = false;
            foreach (var p in sel) {
                size += p.download_size;
                reboot |= p.needs_reboot;
                unknown |= p.size_unknown;
                maximum |= p.size_is_maximum;
            }
            string text;
            if (sel.length == 0) {
                text = _("Nothing selected");
            } else {
                string sz;
                sz = Format.download_size (size, unknown, maximum);
                text = ngettext ("%d selected", "%d selected", model.selected_count ()).printf (model.selected_count ())
                       + " · " + sz + (reboot ? " · " + _("restart needed") : "");
            }
            summary.label = text;
            update_button.sensitive = live && sel.length > 0;
            update_button.label = model.all_selected () ? _("Update All") : _("Update");
        }

        /* True if a background check counts for "Last checked", and the text goes on with the time. */
        public async bool smoke_last_checked () {
            var app_check = host.settings.last_check;
            host.settings.last_check = 1000;
            Snapshot.mark_background_check (true);
            update_empty ();
            bool right = empty_sub.label == _("Last checked %s.").printf (_("just now"));
            // An hour later, with nothing refreshed. The page is shown anew so that its clock runs faster.
            holding = true;   // the background check reloads the list
            states.visible_child_name = "blank";
            Timeout.add (400, smoke_last_checked.callback); yield;
            clock_seconds = 1;
            states.visible_child_name = "empty";
            Timeout.add (600, smoke_last_checked.callback); yield;
            Snapshot.set_background_check (get_real_time () / 1000000 - 3600);
            Timeout.add (1600, smoke_last_checked.callback); yield;
            right &= empty_sub.get_mapped () && empty_sub.label != _("Last checked %s.").printf (_("just now"));
            release ();
            Timeout.add (400, smoke_last_checked.callback); yield;
            clock_seconds = 30;
            host.settings.last_check = app_check;
            return right;
        }

        /* Notes from the network come after the page is drawn. True if they get the height they need. */
        public async bool smoke_late_notes () {
            notes_gen++;
            // A new box, as GTK decides at the first measuring.
            notes_page.remove (notes_box);
            notes_page = null;
            notes_box = new TextBox ();
            place_notes (list_box);
            var place = new TextBox ();
            notes_box.add (place);
            // Waits for the layout and not for a time, as a busy system can be slow. The bug doesn't go away by itself.
            for (int i = 0; i < 50 && (i < 3 || notes_box.get_allocated_width () <= 1); i++) {
                Timeout.add (100, smoke_late_notes.callback); yield;
            }
            var n = new Notes ();
            n.title = "Late";
            n.excerpt = string.nfill (60, 'x').replace ("x", "wrapped text ");
            var card = new NotesCard (n);
            place.add (card);
            place.show_all ();
            bool fits = false;
            int needs = 0, nat;
            for (int i = 0; i < 50 && !fits; i++) {
                Timeout.add (100, smoke_late_notes.callback); yield;
                if (card.get_allocated_width () <= 1) continue;
                card.get_preferred_height_for_width (card.get_allocated_width (), out needs, out nat);
                fits = card.get_mapped () && notes_box.get_allocated_height () >= needs;
            }
            if (!fits) print ("smoke: page %s, card shown %s, %d wide, needs %d, has %d\n", states.visible_child_name, card.get_mapped ().to_string (),
                              card.get_allocated_width (), needs, notes_box.get_allocated_height ());
            // Long lists in them are folded.
            n = new Notes ();
            n.title = "Folded";
            n.excerpt = n.excerpt_markup = "Short";
            n.markup = "Some text, then a list of many packages";
            n.parts.add (new NotesPart ("", "Some text"));
            n.parts.add (new NotesPart ("Packages", "a list of many packages"));
            card = new NotesCard (n);
            place.add (card);
            place.show_all ();
            Timeout.add (200, smoke_late_notes.callback); yield;
            if (!yield card.smoke_unfold ()) { print ("smoke: a folded part of the notes doesn't open\n"); fits = false; }
            add_notes ();
            return fits;
        }

        /*
         * True if saved notes are shown at once, also with the last session's
         * list, and a reload leaves the same card. Also if no module has any.
         */
        public async bool smoke_saved_notes () {
            bool any = false;
            foreach (var p in host.settings.notes_for (model, host.registry)) any |= p.saved_notes () != null;
            if (!any) return true;
            foreach (var c in notes_box.get_children ()) c.destroy ();
            live = false;
            add_notes ();
            live = true;
            var card = first_card ();
            if (card == null) return false;
            yield reload ();
            Timeout.add (200, smoke_saved_notes.callback); yield;
            return first_card () == card;
        }

        private NotesCard? first_card () {
            foreach (var c in notes_box.get_children ()) {
                var place = c as NotesPlace;
                if (place != null && place.card != null) return place.card;
            }
            return null;
        }

        public PackageAction[] smoke_actions () {
            PackageAction[] acts = {};
            foreach (var p in model.selected_packages ()) acts += new PackageAction (ActionKind.UPGRADE, p.pkg_ref);
            return acts;
        }

        private void on_update () {
            PackageAction[] acts = {};
            foreach (var p in model.selected_packages ()) acts += new PackageAction (ActionKind.UPGRADE, p.pkg_ref);
            host.apply.begin (acts, Operation.UPDATE);
        }
    }

    /* One source with a header and its rows. All-or-nothing groups have no row checkboxes. */
    public class UpdateSection : Gtk.Box {
        private UpdateGroup group;
        private Gtk.CheckButton check;
        private bool syncing = false;

        public UpdateSection (UpdateGroup g, RowColumns cols, PageHost host) {
            Object (orientation: Gtk.Orientation.VERTICAL, spacing: 0);
            group = g;

            var head = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            head.get_style_context ().add_class ("sm-section");
            // A plain arrow, since some themes draw a circle around focused flat buttons.
            var arrow = new Gtk.Image.from_icon_name ("pan-down-symbolic", Gtk.IconSize.BUTTON);
            var arrow_box = new Gtk.EventBox ();
            arrow_box.add (arrow);
            arrow_box.tooltip_text = _("Show or hide");
            arrow_box.valign = Gtk.Align.CENTER;
            head.add (arrow_box);
            check = new Gtk.CheckButton ();
            check.valign = Gtk.Align.CENTER;
            check.tooltip_text = g.all_or_none ? _("Update all %s packages").printf (g.title) : _("Select all in %s").printf (g.title);
            check.toggled.connect (() => {
                if (syncing) return;
                g.set_all (check.inconsistent ? true : check.active);
            });
            head.add (check);
            g.changed.connect (sync_check);
            sync_check ();
            var title = new Gtk.Label (g.title);
            title.get_style_context ().add_class ("sm-section-title");
            var title_box = new Gtk.EventBox ();
            title_box.add (title);
            head.add (title_box);
            var totals = Util.dim_label (totals_text (g));
            totals.hexpand = true;
            totals.xalign = 1;
            totals.tooltip_text = totals.label;
            totals.ellipsize = Pango.EllipsizeMode.END;
            head.add (totals);
            add (head);

            var body = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
            if (g.subtitle != "") title_box.tooltip_text = g.subtitle;
            body.margin_top = 4;
            var lb = Util.framed_list ();
            lb.row_activated.connect ((row) => {
                var r = row as UpdateRow;
                if (r != null && r.package != null) host.show_details.begin (r.package);
            });

            foreach (var p in g.items) lb.add (new UpdateRow (p, g, cols));
            var loose = g.unclaimed_companions ();
            if (loose.length > 0) lb.add (new UpdateRow.companions (loose, g, cols));

            // Long lists show the first rows and "Show all".
            Gtk.ListBoxRow? more = null;
            if (g.items.length > PREVIEW) {
                more = new Gtk.ListBoxRow ();
                more_label = new Gtk.Label ("");
                more_label.margin = 10;
                more_label.get_style_context ().add_class ("sm-more");
                more.add (more_label);
                lb.add (more);
                lb.set_filter_func ((row) => {
                    if (expanded || row == more) return true;
                    var r = row as UpdateRow;
                    return r == null || r.package == null || row.get_index () < PREVIEW;
                });
                update_more_label ();
            }
            lb.row_activated.connect ((row) => {
                if (row != more) return;
                expanded = !expanded;
                update_more_label ();
                lb.invalidate_filter ();
            });
            body.add (lb);

            var rev = new Gtk.Revealer ();
            rev.add (body);
            rev.reveal_child = true;
            rev.margin_bottom = 6;
            add (rev);
            var toggle = new Gtk.GestureMultiPress (arrow_box);
            toggle.released.connect (() => rev.reveal_child = !rev.reveal_child);
            var toggle2 = new Gtk.GestureMultiPress (title_box);
            toggle2.released.connect (() => rev.reveal_child = !rev.reveal_child);
            gestures = { toggle, toggle2 };
            rev.notify["reveal-child"].connect (() =>
                arrow.icon_name = rev.reveal_child ? "pan-down-symbolic" : "pan-end-symbolic");
        }

        const int PREVIEW = 6;
        private bool expanded = false;
        private Gtk.Label? more_label = null;
        private Gtk.Gesture[] gestures;   // GTK3 widgets don't own their gestures

        private void update_more_label () {
            if (more_label == null) return;
            if (expanded) more_label.label = _("Show fewer");
            else more_label.label = ngettext ("Show all %d update", "Show all %d updates", group.items.length).printf (group.items.length);
        }

        private void sync_check () {
            syncing = true;
            var st = group.state ();
            check.inconsistent = st == CheckState.SOME;
            check.active = st == CheckState.ALL;
            syncing = false;
        }

        private static string totals_text (UpdateGroup g) {
            int sec = 0;
            bool reboot = false, maximum = false;
            uint64 size = 0;
            foreach (var p in g.items) {
                if (p.is_security) sec++;
                reboot |= p.needs_reboot;
                maximum |= p.size_is_maximum;
                size += p.download_size;
            }
            string[] parts = { ngettext ("%d update", "%d updates", g.count ()).printf (g.count ()) };
            if (sec > 0) parts += ngettext ("%d security", "%d security", sec).printf (sec);
            if (reboot) parts += _("restart needed");
            if (size > 0) parts += Format.download_size (size, false, maximum);
            return string.joinv (" · ", parts);
        }
    }

    /* One update, or the Flatpak runtimes that no listed app uses. */
    public class UpdateRow : Gtk.ListBoxRow {
        public Package? package = null;
        private Gtk.Box badge_wrap;

        public UpdateRow (Package p, UpdateGroup g, RowColumns cols) {
            package = p;
            string? extra = null;
            var rts = g.companions_for (p);
            if (rts.length > 0) {
                string[] names = {};
                foreach (var r in rts) names += Format.runtime_label (r);
                extra = _("Also updates %s").printf (string.joinv (", ", names));
            }
            build (p.name, p.summary, extra, Util.package_icon (p, Util.LIST_ICON_SIZE), cols,
                   Format.version_change (p),
                   p.download_size > 0 ? Format.size ((int64) p.download_size) : null,
                   g, p);
            var badges = RowColumns.inner (badge_wrap);
            if (p.is_security) badges.add (Util.badge (_("security"), "problem"));
            if (p.needs_reboot) badges.add (Util.badge (_("restart"), "reboot"));
        }

        public UpdateRow.companions (GenericArray<Package> runtimes, UpdateGroup g, RowColumns cols) {
            string[] names = {};
            foreach (var p in runtimes) names += Format.runtime_label (p);
            var icon = new Gtk.Image.from_icon_name ("application-x-addon-symbolic", Gtk.IconSize.DND);
            icon.pixel_size = 28;
            icon.width_request = Util.LIST_ICON_SIZE;   // the names line up
            icon.get_style_context ().add_class ("dim-label");
            build (_("Runtimes and extensions"), string.joinv (", ", names),
                   g.items.length > 0 ? _("Updated together with the apps") : null, icon, cols, "", null, g, null);
            tooltip_text = string.joinv ("\n", names);
            activatable = false;
        }

        private void build (string title, string subtitle, string? extra, Gtk.Widget icon, RowColumns cols,
                            string version, string? size, UpdateGroup g, Package? p) {
            activatable = p != null;
            var box = Util.row_box (8);

            // Checkboxes only where items can be picked one by one.
            if (p != null && !g.all_or_none) {
                var check = new Gtk.CheckButton ();
                check.valign = Gtk.Align.CENTER;
                check.active = g.is_selected (p);
                check.toggled.connect (() => g.set_selected (p, check.active));
                g.changed.connect (() => { if (check.active != g.is_selected (p)) check.active = g.is_selected (p); });
                box.add (check);
            }
            box.add (icon);
            Responsive.hide_when_compact (icon);

            var text = new Gtk.Box (Gtk.Orientation.VERTICAL, 2);
            text.hexpand = true;
            var name = new Gtk.Label (title);
            name.xalign = 0;
            name.ellipsize = Pango.EllipsizeMode.END;
            name.width_chars = 10;   // other columns are hidden first
            name.get_style_context ().add_class ("sm-pkg-name");
            text.add (name);
            var sum = Util.dim_label (subtitle);
            sum.ellipsize = Pango.EllipsizeMode.END;
            text.add (sum);
            if (extra != null) {
                var e = Util.dim_label (extra);
                e.ellipsize = Pango.EllipsizeMode.END;
                e.get_style_context ().add_class ("sm-small");
                text.add (e);
            }
            box.add (text);

            badge_wrap = cols.badge_box ();
            box.add (badge_wrap);
            box.add (cols.version_label (version, size));
            add (box);
        }
    }
}

namespace SolSM.App {
    /* Where a provider's card goes, empty while it has none. */
    public class NotesPlace : TextBox {
        public NotesProvider provider { get; private set; }
        public NotesCard? card { get; private set; default = null; }
        private Notes? shown = null;

        public NotesPlace (NotesProvider provider) {
            base ();
            this.provider = provider;
        }

        /* Shows these notes, or none. The card is only replaced if something changed. */
        public void fill (Notes? notes) {
            if (notes != null && shown != null && notes.same_as (shown)) return;
            if (card != null) card.destroy ();
            card = null;
            shown = notes;
            if (notes == null) return;
            card = new NotesCard (notes);
            add (card);
            card.show_all ();
        }
    }

    /* Update notes: an excerpt that expands, and a link. */
    public class NotesCard : Gtk.Box {
        private bool expanded = false;
        /* Made when it's first opened, then kept with what is unfolded in it. */
        private Gtk.Box? whole = null;
        private Gtk.Label? toggle = null;    // "Show more"

        public NotesCard (Notes n) {
            Object (orientation: Gtk.Orientation.VERTICAL, spacing: 0);
            var frame = new Gtk.Frame (null);
            frame.get_style_context ().add_class ("sm-list");
            frame.margin_top = 10;
            var box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 12);
            box.margin = 12;
            var icon = new Gtk.Image.from_icon_name ("dialog-information-symbolic", Gtk.IconSize.DND);
            icon.valign = Gtk.Align.START;
            box.add (icon);
            var text = new Gtk.Box (Gtk.Orientation.VERTICAL, 4);
            text.hexpand = true;
            var t = new Gtk.Label (n.title);
            t.xalign = 0;
            t.get_style_context ().add_class ("sm-pkg-name");
            text.add (t);
            // Markup when Pango accepts it, plain text otherwise.
            bool rich = valid_markup (n.markup) && valid_markup (n.excerpt_markup);
            string short_text = rich ? n.excerpt_markup : n.excerpt;
            string long_text = rich ? n.markup : n.full_text;
            var body = body_label (short_text, rich);
            text.add (body);

            var links = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 18);
            // The whole post, collapsed to the first lines.
            bool more = long_text != "" && long_text.length > short_text.length + 10;
            if (more) {
                toggle = new Gtk.Label (null);
                toggle.set_markup ("<a href=\"more\">%s</a>".printf (_("Show more")));
                toggle.activate_link.connect (() => {
                    expanded = !expanded;
                    if (whole == null) {
                        whole = whole_text (n, long_text, rich);
                        text.add (whole);
                        text.reorder_child (whole, 2);   // below the title and the excerpt
                    }
                    body.visible = !expanded;
                    whole.visible = expanded;
                    toggle.set_markup ("<a href=\"more\">%s</a>".printf (expanded ? _("Show less") : _("Show more")));
                    return true;
                });
                links.add (toggle);
            }
            foreach (var l in n.links) {
                var link = new Gtk.Label (null);
                link.set_markup ("<a href=\"%s\">%s</a>".printf (Markup.escape_text (l.url), Markup.escape_text (l.label)));
                link.tooltip_text = l.url;
                links.add (link);
            }
            text.add (links);
            box.add (text);
            frame.add (box);
            add (frame);
        }

        private static Regex? link_re = null;

        /* Links are GtkLabel's own addition, so Pango checks the rest. */
        private static bool valid_markup (string m) {
            if (m == "") return false;
            try {
                if (link_re == null) link_re = new Regex ("</?a\\b[^>]*>");
                var plain = link_re.replace (m, -1, 0, "");
                return Pango.parse_markup (plain, -1, 0, null, null, null);
            } catch (Error e) { return false; }
        }

        private static Gtk.Label body_label (string s, bool rich) {
            var l = Util.dim_label ("");
            l.xalign = 0;
            l.wrap = true;
            l.selectable = true;
            if (rich) l.set_markup (s);
            else l.label = s;
            return l;
        }

        /* The whole post, with its long lists folded if it says which. */
        private static Gtk.Box whole_text (Notes n, string text, bool rich) {
            var box = new TextBox (8);
            bool in_parts = rich && n.parts.length > 0;
            foreach (var p in n.parts) in_parts &= valid_markup (p.markup);
            if (!in_parts) {
                box.add (body_label (text, rich));
            } else foreach (var p in n.parts) {
                var l = body_label (p.markup, true);
                if (p.title == "") {
                    if (p != n.parts[0]) l.margin_top = 8;   // away from the list before it
                    box.add (l);
                    continue;
                }
                box.add (fold_of (p.title, l));
            }
            box.show_all ();
            return box;
        }

        /*
         * A folded part. The arrow is the one the update groups have, as themes
         * draw an expander's own in their own ways (hidden in the CSS).
         */
        private static Gtk.Expander fold_of (string title, Gtk.Label text) {
            var arrow = new Gtk.Image.from_icon_name ("pan-end-symbolic", Gtk.IconSize.BUTTON);
            var name = new Gtk.Label (title);
            name.get_style_context ().add_class ("sm-pkg-name");
            var head = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 4);
            head.get_style_context ().add_class ("dim-label");   // as the text around it
            head.add (arrow);
            head.add (name);
            var fold = new Gtk.Expander (null);
            fold.get_style_context ().add_class ("sm-fold");
            fold.label_widget = head;
            fold.notify["expanded"].connect (() => arrow.icon_name = fold.expanded ? "pan-down-symbolic" : "pan-end-symbolic");
            text.margin_top = 6;
            text.margin_start = 20;   // under the title, not the arrow
            fold.add (text);
            return fold;
        }

        /* Opens the whole text and its first folded part. True if parts start folded and then show their text. For the smoke test. */
        public async bool smoke_unfold () {
            toggle.activate_link ("more");
            Gtk.Expander? fold = null;
            foreach (var c in whole.get_children ()) if (fold == null) fold = c as Gtk.Expander;
            if (fold == null || fold.expanded) return false;
            Timeout.add (300, smoke_unfold.callback); yield;
            int text, min, folded = fold.get_allocated_height ();
            fold.get_child ().get_preferred_height (out min, out text);
            fold.expanded = true;
            for (int i = 0; i < 50 && fold.get_allocated_height () < folded + text; i++) {
                Timeout.add (100, smoke_unfold.callback); yield;
            }
            return folded > 1 && fold.get_allocated_height () >= folded + text;
        }
    }
}

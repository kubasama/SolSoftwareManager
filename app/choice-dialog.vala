/* What a maintenance task could remove, each with a check box. Nothing is selected at first. */
namespace SolSM.App {

    public class ChoiceDialog : Gtk.Dialog {
        private GenericArray<TaskItem> items;
        private GenericArray<Gtk.CheckButton> checks = new GenericArray<Gtk.CheckButton> ();
        private Gtk.CheckButton all;
        private Gtk.Label total;
        private Gtk.Widget ok;
        private bool syncing = false;

        public ChoiceDialog (Gtk.Window parent, ChoiceTask task, GenericArray<TaskItem> items) {
            Object (transient_for: parent, modal: true, use_header_bar: 1,
                    title: task.title, default_width: 520, default_height: 520);
            this.items = items;
            var cancel = add_button (_("Cancel"), Gtk.ResponseType.CANCEL);
            ok = add_button (task.choice_action, Gtk.ResponseType.ACCEPT);
            ok.get_style_context ().add_class ("destructive-action");

            var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 6);
            box.margin = 18;
            foreach (var text in new string[] { task.description, task.choice_note }) {
                var l = new Gtk.Label (text);
                l.wrap = true;
                l.xalign = 0;
                l.width_chars = 20;
                l.max_width_chars = 60;
                if (text == task.choice_note) l.get_style_context ().add_class ("dim-label");
                box.add (l);
            }

            var head = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 12);
            head.margin_top = 12;
            head.margin_start = head.margin_end = 11;   // in line with the rows
            all = new Gtk.CheckButton.with_label (_("Select all"));
            all.toggled.connect (() => {
                if (syncing) return;
                syncing = true;
                all.inconsistent = false;
                foreach (var c in checks) c.active = all.active;
                syncing = false;
                update ();
            });
            head.add (all);
            total = Util.dim_label ("");
            total.hexpand = true;
            total.xalign = 1;
            head.add (total);
            box.add (head);

            var list = Util.framed_list ();
            foreach (var i in items) list.add (row (i));
            // A click anywhere on a row selects it.
            list.row_activated.connect ((r) => { var c = checks[r.get_index ()]; c.active = !c.active; });
            box.add (list);

            ((Gtk.Box) GtkCompat.dialog_content (this)).add (Util.vscroll (box));
            GtkCompat.dialog_content (this).show_all ();
            update ();
            cancel.grab_focus ();
        }

        private Gtk.ListBoxRow row (TaskItem item) {
            var r = new Gtk.ListBoxRow ();
            var box = Util.row_box (8);
            var check = new Gtk.CheckButton ();
            check.toggled.connect (() => { if (!syncing) update (); });
            check.get_accessible ().accessible_name = item.title;
            checks.add (check);
            box.add (check);

            var p = new Package (new PackageRef ("", item.id), SourceKind.OTHER, item.title);
            p.appstream_id = item.id;
            p.icon_path = item.icon_path;
            box.add (Util.package_icon (p, 32));

            var text = new Gtk.Box (Gtk.Orientation.VERTICAL, 2);
            text.hexpand = true;
            text.valign = Gtk.Align.CENTER;
            var name = new Gtk.Label (item.title);
            name.xalign = 0;
            name.ellipsize = Pango.EllipsizeMode.END;
            name.get_style_context ().add_class ("sm-pkg-name");
            text.add (name);
            if (item.title != item.id) {
                var id = Util.dim_label (item.id);
                id.ellipsize = Pango.EllipsizeMode.MIDDLE;
                text.add (id);
            }
            box.add (text);

            var size = new Gtk.Label (Format.size ((int64) item.size));
            size.xalign = 1;
            box.add (size);

            if (item.folder != null) {
                var open = new Gtk.Button.from_icon_name ("folder-open-symbolic", Gtk.IconSize.BUTTON);
                open.valign = Gtk.Align.CENTER;
                open.tooltip_text = _("Open folder");
                open.get_accessible ().accessible_name = _("Open folder");
                open.clicked.connect (() => show_folder.begin (item.folder));
                box.add (open);
            }
            r.add (box);
            return r;
        }

        private async void show_folder (string path) {
            try {
                yield GLib.AppInfo.launch_default_for_uri_async (File.new_for_path (path).get_uri (),
                                                            get_display ().get_app_launch_context (), null);
            } catch (Error e) {
                warning ("couldn't open %s: %s", path, e.message);
            }
        }

        /* Ids of the selected items. */
        public string[] chosen () {
            string[] ids = {};
            for (int i = 0; i < checks.length; i++) if (checks[i].active) ids += items[i].id;
            return ids;
        }

        private void update () {
            uint64 bytes = 0;
            int n = 0;
            for (int i = 0; i < checks.length; i++) if (checks[i].active) { bytes += items[i].size; n++; }
            total.label = n == 0 ? "" : ngettext ("%d selected, %s", "%d selected, %s", n).printf (n, Format.size ((int64) bytes));
            ok.sensitive = n > 0;
            syncing = true;
            all.inconsistent = n > 0 && n < checks.length;
            all.active = n > 0 && n == checks.length;
            syncing = false;
        }

        /* Selects one item, as a click does. For the smoke test. */
        public void smoke_select (int i) { checks[i].active = true; }
        public bool smoke_can_go () { return ok.sensitive; }
    }
}

/* The Firmware page: devices from every DeviceProvider, with their versions and updates. */
namespace SolSM.App {

    public class FirmwarePage : Gtk.Box {
        private unowned PageHost host;
        private Gtk.ListBox devices;
        private Gtk.Label count;
        private uint gen = 0;

        public FirmwarePage (PageHost host) {
            Object (orientation: Gtk.Orientation.VERTICAL, spacing: 0);
            this.host = host;
            var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 8);
            box.margin = 18;

            count = Util.dim_label ("");
            count.xalign = 0;
            box.add (count);
            devices = new Gtk.ListBox ();
            devices.selection_mode = Gtk.SelectionMode.NONE;
            devices.get_style_context ().add_class ("frame");
            devices.get_style_context ().add_class ("sm-list");
            devices.set_header_func (separators);
            devices.row_activated.connect ((r) => {
                var p = r.get_data<Package> ("package");
                if (p != null) host.show_details.begin (p);
            });
            box.add (devices);

            var sw = Util.vscroll (new Clamp (box));
            add (sw);
        }

        private static void separators (Gtk.ListBoxRow row, Gtk.ListBoxRow? before) {
            if (before != null && row.get_header () == null) row.set_header (new Gtk.Separator (Gtk.Orientation.HORIZONTAL));
        }

        /* Whether any enabled backend provides devices. */
        public bool has_provider () {
            foreach (var b in host.registry.get_backends ()) if (b is DeviceProvider) return true;
            return false;
        }

        public async void reload () {
            uint my = ++gen;
            var devs = new GenericArray<Package> ();
            foreach (var b in host.registry.get_backends ()) {
                if (!(b is DeviceProvider)) continue;
                var dp = (DeviceProvider) b;
                try {
                    foreach (var d in yield dp.list_devices ()) devs.add (d);
                } catch (Error e) {
                    warning ("%s: devices: %s", b.id, e.message);
                }
            }
            if (my != gen) return;   // a newer reload started

            foreach (var c in devices.get_children ()) c.destroy ();
            int ups = 0;
            foreach (var p in devs) if (p.state == PackageState.UPDATABLE) ups++;
            var cols = new RowColumns ();
            foreach (var p in devs) {
                var row = new FirmwareRow (p, host, cols, ups > 0);
                row.set_data<Package> ("package", p);
                devices.add (row);
            }
            string text;
            if (devs.length == 0) text = _("No devices that can get firmware updates.");
            else text = ngettext ("%d device", "%d devices", devs.length).printf (devs.length);
            if (ups > 0) text += " · " + ngettext ("%d update", "%d updates", ups).printf (ups);
            count.label = text;
            devices.visible = devs.length > 0;

            devices.show_all ();
        }
    }

    /* A device, looking like a package in Browse and Installed. */
    public class FirmwareRow : PackageRow {
        /* keep_place: without an update, leaves the space of the button other devices have. */
        public FirmwareRow (Package p, PageHost host, RowColumns cols, bool keep_place) {
            base (cols, 18);   // "0.1.42 → 0.1.46"
            Util.set_package_icon (icon, p, Util.LIST_ICON_SIZE);
            title.label = p.name;
            sum.label = p.summary ?? "";
            bool update = p.state == PackageState.UPDATABLE;
            version.set_text (update ? Format.version_change (p) : p.installed_version ?? "");
            if (update && p.needs_reboot)
                Util.set_badges (badges, { Util.BadgeSpec () { text = _("restart"), css = "reboot", tip = _("Applied on the next restart") } });
            button.label = _("Update");
            button.get_style_context ().add_class ("suggested-action");
            button.clicked.connect (() => host.apply.begin ({ new PackageAction (ActionKind.UPGRADE, p.pkg_ref) }, Operation.UPDATE));
            button.set_child_visible (update);
            button.no_show_all = !update && !keep_place;
        }
    }
}

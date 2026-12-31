/*
 * Notes: news shown on the Updates page, such as a distribution's weekly
 * post. A module of its own in notes/, next to the package managers in
 * backends/: neither knows about the other.
 *
 * A module registers a NotesProvider (BackendRegistry.register_notes). The app
 * gives each one a switch in Preferences and a card on the Updates page.
 */
namespace SolSM {

    /* A link under the notes, e.g. to the post and to its discussion. */
    public class NotesLink : Object {
        public string label;
        public string url;
        public NotesLink (string label, string url) { this.label = label; this.url = url; }
    }

    /* A piece of the whole text: running text, or with a title a section that starts folded. */
    public class NotesPart : Object {
        public string title;
        public string markup;
        public NotesPart (string title, string markup) { this.title = title; this.markup = markup; }
    }

    /* One card. */
    public class Notes : Object {
        public string title = "";
        public GenericArray<NotesLink> links = new GenericArray<NotesLink> ();
        public string excerpt = "";
        /* The whole text, "" if only the excerpt is known. */
        public string full_text = "";
        /* The same as GtkLabel markup. "" if there is none. */
        public string markup = "";
        public string excerpt_markup = "";
        /* The markup in pieces, if some of it is better folded, such as long lists. Empty if not. */
        public GenericArray<NotesPart> parts = new GenericArray<NotesPart> ();

        /* Whether a card would look the same. */
        public bool same_as (Notes o) {
            if (title != o.title || excerpt != o.excerpt || full_text != o.full_text || markup != o.markup
                || excerpt_markup != o.excerpt_markup || links.length != o.links.length
                || parts.length != o.parts.length) return false;
            for (int i = 0; i < parts.length; i++)
                if (parts[i].title != o.parts[i].title || parts[i].markup != o.parts[i].markup) return false;
            for (int i = 0; i < links.length; i++)
                if (links[i].label != o.links[i].label || links[i].url != o.links[i].url) return false;
            return true;
        }
    }

    /* When a provider's notes are shown. */
    public enum NotesTiming {
        /* Whenever there are any: news on its own. */
        ALWAYS,
        /* Only while the distribution's own packages have updates: notes about those updates. */
        WITH_SYSTEM_UPDATES,
        /* Only while one of the groups in updates_of () has updates: notes about one package manager. */
        WITH_UPDATES_OF
    }

    public interface NotesProvider : Object {
        /* Remembers its switch in the settings, so never change it. */
        public abstract string id { get; }
        /* For the switch in Preferences. */
        public abstract string title { get; }
        public abstract string description { get; }

        /*
         * Whether the notes are for this system. Checked once, at start. Decided
         * by the system itself (Environment.get_os_info), not by which package
         * managers are there.
         */
        public abstract bool is_available ();

        public virtual NotesTiming timing () { return NotesTiming.ALWAYS; }
        /*
         * With WITH_UPDATES_OF: ids of groups on the Updates page (UpdateGroupInfo.id),
         * which for most are the backend's id: "apt", "flatpak". Only names, so the
         * notes don't depend on the backend. If it isn't there, they aren't shown.
         */
        public virtual string[] updates_of () { return {}; }

        /*
         * The current notes, or null if there are none or they can't be had.
         * Never throws, as updates don't wait for news. Asked each time the
         * Updates page reloads, so downloads should be cached. The background
         * check asks too, in a process of its own, so the cache is on the disk.
         */
        public abstract async Notes? fetch_notes (Cancellable? cancellable = null);

        /*
         * What is known without a download, or null. The page shows it at once,
         * until fetch_notes () has an answer. Must be quick.
         */
        public virtual Notes? saved_notes () { return null; }
    }
}

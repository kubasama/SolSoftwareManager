/*
 * Tasks for the Maintenance page. Separate from Backend because not every
 * task belongs to a package manager.
 */
namespace SolSM {

    public enum TaskImpact {
        SAFE,          // nothing can break, e.g. clearing the cache
        REVIEW,        // show the list first, e.g. orphans
        INFORMATIONAL, // changes nothing
        REPAIR,        // checks and fixes what's broken
        RUN            // does a fixed repair job, e.g. rebuilding a database
    }

    /*
     * Where a task goes on the Maintenance page. Each provider says which
     * category its tasks are in; tasks of one category are listed together
     * whoever provides them. The page names the categories, so the names are
     * translated once and nothing is matched by text. In page order.
     */
    public enum TaskCategory {
        FREE_SPACE,   // removes what isn't needed: caches, orphans, old versions
        REPAIR,       // checks the installed software and fixes it
        INFORMATION   // reports something and changes nothing
    }

    /* Result of a dry run: what the task would do. */
    public class TaskEstimate : Object {
        public uint64   reclaimable_bytes { get; set; default = 0; }
        public string[] items             { get; set; default = {}; }
        public string   summary           { get; set; default = ""; } // "1.8 GB in 412 cached packages"
        /* Files of the user's own, so not counted as space that can be freed. */
        public bool     user_data         { get; set; default = false; }
        /* What a ChoiceTask offers. */
        public GenericArray<TaskItem> choices { get; set; default = new GenericArray<TaskItem> (); }
    }

    /* One thing a ChoiceTask can remove. */
    public class TaskItem : Object {
        public string  id        { get; construct; }
        public string  title     { get; set; }
        public string? folder    { get; construct; }   // can be opened to look at it
        public uint64  size      { get; set; default = 0; }
        public string? icon_path { get; set; default = null; }
        public TaskItem (string id, string title, string? folder = null) {
            Object (id: id, title: title, folder: folder);
        }
    }

    public interface MaintenanceTask : Object {
        public abstract string     id          { get; }  // "eopkg.delete-cache"
        public abstract string     title       { get; }  // "Clear package cache"
        public abstract string     description { get; }
        public abstract TaskImpact impact      { get; }
        public abstract TaskCategory category  { get; }
        public abstract bool       needs_root  { get; }

        /* Must be cheap and have no side effects. */
        public abstract async TaskEstimate estimate (Cancellable? cancellable = null) throws Error;

        public abstract async void run (ProgressSink sink, Cancellable? cancellable = null) throws Error;

        /* Whether the computer has to restart after it succeeded. The app then shows its restart bar. */
        public virtual bool needs_restart () { return false; }

        /* What the last run found, or null. */
        public virtual string? outcome () { return null; }
    }

    /*
     * A task where the user picks what goes, with nothing picked beforehand.
     * The app lists estimate ().choices and calls choose () before run (),
     * which touches nothing else.
     */
    public interface ChoiceTask : MaintenanceTask {
        public abstract string choice_note   { get; }  // under the description
        public abstract string choice_action { get; }  // "Move to Trash"
        public abstract void choose (string[] ids);
    }

    public interface MaintenanceProvider : Object {
        public abstract MaintenanceTask[] get_maintenance_tasks ();
    }
}

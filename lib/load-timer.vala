/* How long the steps of a backend's load take, on stderr with SOL_SM_TIMING=1. */
namespace SolSM {

    public class LoadTimer {
        private bool on = Environment.get_variable ("SOL_SM_TIMING") != null;
        private int64 last = get_monotonic_time ();

        /* The time since the last call, or since this was made. */
        public void tick (string step) {
            if (!on) return;
            var now = get_monotonic_time ();
            stderr.printf ("  [load] %-32s %5" + int64.FORMAT + " ms\n", step, (now - last) / 1000);
            last = now;
        }
    }
}

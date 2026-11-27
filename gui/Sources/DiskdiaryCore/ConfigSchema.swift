/// The settings the config file accepts, per section kind, and the ones that
/// must be whole numbers or yes/no. The engine checks a config against these.
public enum ConfigSchema {
    /// Known keys of each section kind, in the order `.diskdiary-job.conf` lists them.
    public static let knownKeys: [String: [String]] = [
        "global": ["rsync", "log_dir", "notify", "rsync_log", "rsync_log_mb"],
        "job": ["source", "dest", "source_uuid", "dest_uuid", "exclude", "default_excludes", "skip_caches",
                "skip_backup_excluded", "cross_mounts", "rsync_options", "keep_last", "keep_hourly", "keep_daily",
                "keep_weekly", "keep_monthly", "keep_yearly", "min_interval", "min_free_gb", "auto",
                "allow_internal", "max_shrink", "verify_every", "kind", "iphone_mode", "device", "delete_source", "iphone_clone"],
        "keepalive": ["volume", "volume_uuid", "interval"],
        "photos": ["device", "folder", "by_year", "delete_from_device", "compare_contents", "auto", "min_interval"],
    ]
    public static let numericKeys: Set<String> = [
        "keep_last", "keep_hourly", "keep_daily", "keep_weekly", "keep_monthly", "keep_yearly", "min_interval",
        "min_free_gb", "interval", "max_shrink", "verify_every", "rsync_log_mb",
    ]
    public static let boolKeys: Set<String> = [
        "notify", "rsync_log", "default_excludes", "skip_caches", "skip_backup_excluded", "cross_mounts", "auto",
        "allow_internal", "delete_source", "iphone_clone", "by_year", "delete_from_device", "compare_contents",
    ]
}

/// Environment variable naming the data directory that holds both the app
/// database (`skotiq.db`, skotiq_core's `skotiqDatabaseDirEnv`) and the host's
/// pairing store (`pairing.db`). Headless and systemd deployments set it.
const pairingDatabaseDirEnv = 'SKOTIQ_DATABASE_DIR';

/// Model barrel for the 7.0 Darkroom data layer: the non-destructive recipe
/// record, the durable dawn-job queue entry, and the delivery destination +
/// journal records.
///
/// The tables behind these (`recipes`, `darkroom_jobs`, `delivery_targets`,
/// `delivery_journal`) are declared in `database/schema/darkroom.drift` and
/// reached through `RecipesDao` / `DarkroomJobsDao` / `DeliveryTargetsDao` /
/// `DeliveryJournalDao`.
library;

export 'darkroom_catalog.dart';
export 'darkroom_job.dart';
export 'darkroom_links.dart';
export 'delivery.dart';
export 'recipe.dart';
export 'recipe_sidecar.dart';
export 'recipe_step.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'database_provider.dart';
import '../services/darkroom_job_store.dart';

final darkroomJobStoreProvider = Provider<DarkroomJobStore>(
  (ref) => DarkroomJobStore(ref.watch(darkroomJobsDaoProvider)),
);

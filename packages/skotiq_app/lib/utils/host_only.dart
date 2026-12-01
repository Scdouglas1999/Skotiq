/// The one gate for features whose data lives only on the imaging host.
///
/// A host-only feature works on the host's own database and files, so whether
/// this machine may use it is a fact about what this process IS: a client (the
/// phone app, a `--remote-host` desktop, the phone's demo rig) owns none of the
/// host's rows, linked or not. The gate asks [isRemoteClientProvider] first,
/// never the link alone: before a client's first handshake and after every
/// drop the link reads "not remote" about a machine whose own database no
/// host reads.
///
/// A feature the host serves over the link ([HostOnlyFeature.linkedHostServes])
/// opens on a client only while it is linked: then its calls go to the host.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/providers.dart';

/// What a Darkroom control says on a client.
const String kDarkroomHostOnlyRefusal =
    'The Darkroom works on the imaging host, where the linear masters are '
    'stored. Open Skotiq there to refine this night.';

/// A feature that only the imaging host can run, with the one sentence every
/// control of it refuses a client with.
enum HostOnlyFeature {
  darkroom(kDarkroomHostOnlyRefusal),

  /// The host keeps and builds the projects; a linked client works on them
  /// through it.
  mosaics(
    'Mosaic projects, their panel masters and stitched images are stored and '
    'built on the imaging host. Link to it to work on them.',
    linkedHostServes: true,
  ),

  /// Publishing, joining and sharing panels with the hub write the host's
  /// own project rows, so they run on the host itself.
  mosaicHub(
    'Collaborative mosaics are published, joined and shared from the imaging '
    'host, where their projects are stored. Open Skotiq there to work on them.',
  );

  const HostOnlyFeature(this.refusal, {this.linkedHostServes = false});

  /// Why a client cannot use this feature, in the words the user reads.
  final String refusal;

  /// Whether a client linked to the host uses the feature through the host.
  final bool linkedHostServes;
}

/// Why this machine cannot use [feature], or null when it can.
final hostOnlyRefusalProvider =
    Provider.family<String?, HostOnlyFeature>((ref, feature) {
  if (!ref.watch(isRemoteClientProvider)) return null;
  if (feature.linkedHostServes && ref.watch(remoteHostProvider) != null) {
    return null;
  }
  return feature.refusal;
});

/// [hostOnlyRefusalProvider] at the moment of a press or a deep link.
String? hostOnlyRefusal(WidgetRef ref, HostOnlyFeature feature) =>
    ref.read(hostOnlyRefusalProvider(feature));

/// [hostOnlyRefusalProvider] for a control being built, so the control follows
/// the role and carries the refusal before anybody reaches for it.
String? watchHostOnlyRefusal(WidgetRef ref, HostOnlyFeature feature) =>
    ref.watch(hostOnlyRefusalProvider(feature));

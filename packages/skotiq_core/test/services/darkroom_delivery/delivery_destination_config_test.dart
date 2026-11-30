// Destination configs written by the 9.5 settings editor
// (test_fixtures/persisted_values/delivery_destination_configs.json) read
// with the typed configs, and the typed edits write the same text the
// editor wrote. The fixture values are made up; no real host or key.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_core/src/models/darkroom/delivery.dart';

import '../../harness/fixture.dart';

ArtifactDestination _row(ArtifactDestinationKind kind, String configJson) =>
    ArtifactDestination(
      id: 1,
      name: 'row',
      kind: kind,
      configJson: configJson,
      enabled: true,
      content: const {ArtifactContent.linearMasters},
      createdAt: DateTime.utc(2026, 11, 30),
      updatedAt: DateTime.utc(2026, 11, 30),
    );

void main() {
  final base =
      fixture('persisted_values/delivery_destination_configs.json')
          as Map<String, dynamic>;
  final pinned = base['sftp_pinned_resaved'] as String;

  test('an SFTP row saved unchanged keeps every key in place', () {
    final config = SftpConfig.of(_row(ArtifactDestinationKind.sftp, pinned));
    expect(config.host, 'office.local');
    expect(config.port, 22);
    expect(config.user, 'astro');
    expect(config.remoteDir, '/srv/astro/incoming');
    expect(config.hostKeyFingerprint, 'SHA256:fixtureFingerprint');
    expect(config.namesRig, isTrue);
    expect(config.rigId, 'shed-rig');
    final saved = config
        .withRigId(config.rigId)
        .withEndpoint(
          host: config.host,
          port: config.port!,
          user: config.user,
          remoteDir: config.remoteDir,
        );
    expect(saved.toJsonText(), pinned);
  });

  test('moving an SFTP row to another host drops both halves of the pin', () {
    final config = SftpConfig.of(_row(ArtifactDestinationKind.sftp, pinned));
    final moved = config
        .withRigId(config.rigId)
        .withEndpoint(
          host: 'new.local',
          port: 22,
          user: 'astro',
          remoteDir: '/srv/astro/incoming',
        );
    expect(moved.toJsonText(), base['sftp_moved_host']);
  });

  test('a new SFTP row and a new folder write what the editor wrote', () {
    final sftp =
        DeliveryDestinationConfig(ArtifactDestinationKind.sftp, const {})
            as SftpConfig;
    expect(
      sftp
          .withEndpoint(
            host: 'office.local',
            port: kDefaultSftpPort,
            user: 'sean',
            remoteDir: '/srv/astro',
          )
          .toJsonText(),
      base['sftp_added'],
    );
    final folder =
        DeliveryDestinationConfig(
              ArtifactDestinationKind.watchedFolder,
              const {},
            )
            as WatchedFolderConfig;
    expect(folder.withPath('/mnt/usb').toJsonText(), base['folder_added']);
  });

  test('a folder edit keeps the free-space floor and the empty rig name', () {
    final stored = _row(
      ArtifactDestinationKind.watchedFolder,
      jsonEncode({'path': '/mnt/nas', 'minFreeBytes': 1000, 'rigId': ''}),
    );
    final config = DeliveryDestinationConfig.of(stored) as WatchedFolderConfig;
    expect(config.minFreeBytes, 1000);
    expect(config.namesRig, isTrue);
    expect(config.rigId, '');
    expect(
      config.withRigId('').withPath('/mnt/attic').toJsonText(),
      base['folder_edited'],
    );
  });

  test('pinning appends the fingerprint and the key to the row', () {
    final row = _row(ArtifactDestinationKind.sftp, base['sftp_added']);
    final pinnedRow = SftpConfig.of(
      row,
    ).withHostKey(fingerprint: 'SHA256:abc', key: 'ssh-ed25519 AAAAkey');
    expect(
      pinnedRow.toJsonText(),
      '{"host":"office.local","port":22,"user":"sean","remoteDir":"/srv/astro",'
      '"hostKeyFingerprint":"SHA256:abc","hostKey":"ssh-ed25519 AAAAkey"}',
    );
  });

  test('missing fields are named in the editor order', () {
    expect(
      SftpConfig.of(
        _row(ArtifactDestinationKind.sftp, '{"host":" ","port":22}'),
      ).missingFields(),
      ['host', 'user', 'remoteDir'],
    );
    expect(
      DeliveryDestinationConfig.of(
        _row(ArtifactDestinationKind.peer, '{"peerId":"office-pc"}'),
      ).missingFields(),
      isEmpty,
    );
    expect(
      DeliveryDestinationConfig.of(
        _row(ArtifactDestinationKind.watchedFolder, 'not json'),
      ).missingFields(),
      ['path'],
    );
  });

  test('a port stored as digits reads for display; strict reads refuse it', () {
    final row = _row(
      ArtifactDestinationKind.sftp,
      '{"host":"h","port":"2222","user":"u","remoteDir":"/d"}',
    );
    expect(SftpConfig.of(row).port, 2222);
    expect(SftpConfig.read(row).values['port'], '2222');
    expect(
      () => SftpConfig.read(_row(ArtifactDestinationKind.sftp, '[1]')),
      throwsA(
        isA<DeliveryFailure>().having(
          (f) => f.kind,
          'kind',
          DeliveryFailureKind.configurationInvalid,
        ),
      ),
    );
  });
}

// What the core device models add to the FRB types they mirror. The field
// list, order, types and field docs come from the FRB classes; this lists only
// where a core model differs. Read by `generate_device_models.dart`.

/// How a model's constructor takes a field that has no entry here.
enum CtorStyle {
  /// As FRB does: a non-null field is required, a nullable one optional.
  required,

  /// A non-null bool or list defaults to false or empty; a nullable field is
  /// optional; any other non-null field needs a default or `required`.
  defaults,
}

class FieldSpec {
  const FieldSpec({
    this.type,
    this.ctorDefault,
    this.required,
    this.jsonDefault,
    this.fromJson,
    this.toJson,
    this.fromBridge,
    this.doc,
  });

  /// The core field type, when it is not the FRB one.
  final String? type;

  /// The constructor default; the field is then optional.
  final String? ctorDefault;

  /// Force the field required (true) or optional (false).
  final bool? required;

  /// What `fromJson` reads for a missing non-null value.
  final String? jsonDefault;

  /// The whole `fromJson` expression; `json` is the map.
  final String? fromJson;

  /// The whole `toJson` value expression.
  final String? toJson;

  /// The whole bridge mapper expression; `b` is the FRB value.
  final String? fromBridge;

  /// The field doc, when the core field means something else than the FRB one.
  final String? doc;
}

class ModelSpec {
  const ModelSpec({
    required this.name,
    required this.frbFile,
    required this.family,
    required this.style,
    required this.doc,
    this.mixin,
    this.mixinFields = const {},
    this.fields = const {},
    this.jsonOrder,
  });

  /// The class name, the same in core and FRB.
  final String name;

  /// The FRB file under `packages/skotiq_bridge/lib/src/`.
  final String frbFile;

  /// Which core library the model is generated into.
  final Family family;
  final CtorStyle style;
  final String doc;

  /// A mixin declared in the model's library with the hand-written members.
  final String? mixin;

  /// The fields the [mixin] reads (they get `@override`).
  final Set<String> mixinFields;
  final Map<String, FieldSpec> fields;

  /// The key order of `toJson`, when the published body has another order
  /// than the Rust struct; every field, once.
  final List<String>? jsonOrder;
}

enum Family {
  capabilities('device_capabilities'),
  status('device_status');

  const Family(this.file);
  final String file;
}

const List<ModelSpec> kDeviceModels = [
  ModelSpec(
    name: 'CameraCapabilities',
    frbFile: 'device_capabilities/types.dart',
    family: Family.capabilities,
    style: CtorStyle.defaults,
    doc: 'What a camera can do, and the state its driver reported with it.',
    mixin: '_CameraSensitivity',
    mixinFields: {
      'isoSpeeds',
      'gainMin',
      'gainMax',
      'canSetGain',
      'canSetOffset',
    },
    fields: {
      'maxWidth': FieldSpec(required: true),
      'maxHeight': FieldSpec(required: true),
      'bitDepth': FieldSpec(required: true, jsonDefault: '16'),
      'maxBinX': FieldSpec(ctorDefault: '1', jsonDefault: '1'),
      'maxBinY': FieldSpec(ctorDefault: '1', jsonDefault: '1'),
      'isoSpeeds': FieldSpec(
        doc:
            'The ISO speeds a DSLR or mirrorless body offers, lowest first, '
            'Auto excluded; empty for a gain camera. Read [sensitivity] rather '
            'than this.',
      ),
    },
  ),
  ModelSpec(
    name: 'MountCapabilities',
    frbFile: 'device_capabilities/types.dart',
    family: Family.capabilities,
    style: CtorStyle.defaults,
    doc: 'What a mount can do, and the state its driver reported with it.',
    fields: {
      'supportedTrackingRates': FieldSpec(
        fromJson: "_parseTrackingRates(json['supportedTrackingRates'])",
      ),
      'trackingRate': FieldSpec(
        fromJson: "_parseTrackingRate(json['trackingRate'])",
      ),
      'axisCount': FieldSpec(ctorDefault: '2', jsonDefault: '2'),
    },
  ),
  ModelSpec(
    name: 'FocuserCapabilities',
    frbFile: 'device_capabilities/types.dart',
    family: Family.capabilities,
    style: CtorStyle.defaults,
    doc: 'What a focuser can do, and the state its driver reported with it.',
    fields: {
      'maxPosition': FieldSpec(required: true),
      'maxIncrement': FieldSpec(required: true),
    },
  ),
  ModelSpec(
    name: 'FilterWheelCapabilities',
    frbFile: 'device_capabilities/types.dart',
    family: Family.capabilities,
    style: CtorStyle.defaults,
    doc:
        'What a filter wheel can do, and the state its driver reported '
        'with it.',
    fields: {
      'positionCount': FieldSpec(required: true),
      'focusOffsets': FieldSpec(fromBridge: 'b.focusOffsets'),
    },
  ),
  ModelSpec(
    name: 'RotatorCapabilities',
    frbFile: 'device_capabilities/types.dart',
    family: Family.capabilities,
    style: CtorStyle.defaults,
    doc: 'What a rotator can do, and the state its driver reported with it.',
  ),
  ModelSpec(
    name: 'DomeCapabilities',
    frbFile: 'device_capabilities/types.dart',
    family: Family.capabilities,
    style: CtorStyle.defaults,
    doc:
        'What a dome can do, and the state its driver reported with it. '
        '[toJson] is the body of `GET /api/dome/capabilities` (after its '
        '`deviceId`) and [fromJson] reads it back; the dome card shows live '
        'status from `domeStateProvider`.',
    jsonOrder: [
      'canSetAzimuth',
      'canSetShutter',
      'canPark',
      'canFindHome',
      'canSyncAzimuth',
      'canSlave',
      'canAbort',
      'slewing',
      'atHome',
      'atPark',
      'slaved',
      'azimuth',
      'shutterStatus',
    ],
    fields: {
      'slewing': FieldSpec(fromJson: "json['slewing'] == true"),
      'atHome': FieldSpec(fromJson: "json['atHome'] == true"),
      'atPark': FieldSpec(fromJson: "json['atPark'] == true"),
      'slaved': FieldSpec(fromJson: "json['slaved'] == true"),
      'shutterStatus': FieldSpec(
        type: 'ShutterStatus',
        ctorDefault: 'ShutterStatus.unknown',
        fromJson: "_parseShutterStatus(json['shutterStatus'])",
        fromBridge: 'shutterStatusFromBridge(b.shutterStatus)',
        doc: '[ShutterStatus.unknown] when the driver did not report one.',
      ),
    },
  ),
  ModelSpec(
    name: 'CameraStatus',
    frbFile: 'device.dart',
    family: Family.status,
    style: CtorStyle.required,
    doc: 'Current status of a connected camera.',
    fields: {
      'state': FieldSpec(fromJson: "_parseCameraState(json['state'])"),
      'binX': FieldSpec(jsonDefault: '1'),
      'binY': FieldSpec(jsonDefault: '1'),
      'maxAdu': FieldSpec(jsonDefault: '65535'),
    },
  ),
  ModelSpec(
    name: 'MountStatus',
    frbFile: 'device.dart',
    family: Family.status,
    style: CtorStyle.required,
    doc: 'Current status of a connected mount.',
    fields: {
      'atHome': FieldSpec(
        type: 'bool',
        fromBridge: 'b.atHome ?? false',
        doc: 'False when the mount cannot say.',
      ),
      'sideOfPier': FieldSpec(
        type: 'PierSide',
        fromJson: "_parsePierSide(json['sideOfPier'])",
        fromBridge:
            'b.sideOfPier == null ? PierSide.unknown : '
            'pierSideFromBridge(b.sideOfPier!)',
        doc: '[PierSide.unknown] when the mount cannot say.',
      ),
      'trackingRate': FieldSpec(
        required: true,
        fromJson: "_parseTrackingRate(json['trackingRate'])",
      ),
      'availability': FieldSpec(
        type: 'Map<String, String>',
        ctorDefault: 'const {}',
        fromJson:
            "(json['availability'] as Map?)?.map("
            '(key, value) => MapEntry(key.toString(), value.toString()),'
            ') ?? const {}',
        fromBridge:
            'b.availability.map('
            '(key, value) => MapEntry(key, fieldAvailabilityToWire(value)),'
            ')',
        doc:
            'Per field, whether the mount reports it: `available`, '
            '`unsupported` or `error: <reason>`.',
      ),
    },
  ),
  ModelSpec(
    name: 'FocuserStatus',
    frbFile: 'device.dart',
    family: Family.status,
    style: CtorStyle.required,
    doc: 'Current status of a connected focuser.',
    fields: {
      'hasTemperature': FieldSpec(
        fromJson:
            "json['hasTemperature'] as bool? ?? "
            "(json['temperature'] != null)",
      ),
    },
  ),
  ModelSpec(
    name: 'FilterWheelStatus',
    frbFile: 'device.dart',
    family: Family.status,
    style: CtorStyle.required,
    doc: 'Current status of a connected filter wheel.',
    mixin: '_CurrentFilterName',
    mixinFields: {'position', 'filterNames'},
  ),
  ModelSpec(
    name: 'RotatorStatus',
    frbFile: 'device.dart',
    family: Family.status,
    style: CtorStyle.required,
    doc: 'Current status of a connected rotator.',
    fields: {
      'mechanicalPosition': FieldSpec(
        fromJson:
            "(json['mechanicalPosition'] as num?)?.toDouble() ?? "
            "(json['position'] as num?)?.toDouble() ?? 0.0",
      ),
    },
  ),
];

// What each device capability and status model reads from JSON and writes
// back: an empty object, a full one, and values off the usual path. The JSON
// is a host route body and a runtime channel value.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/src/models/backend/device_capabilities.dart';
import 'package:skotiq_core/src/models/backend/device_status.dart';

String _sorted(Map<String, dynamic> json) {
  Object? sort(Object? value) => switch (value) {
    Map() => {
      for (final key in value.keys.map((k) => '$k').toList()..sort())
        key: sort(value[key]),
    },
    List() => [for (final item in value) sort(item)],
    _ => value,
  };
  return jsonEncode(sort(json));
}

typedef _Read = Map<String, dynamic> Function(Map<String, dynamic>);

final _models = <String, _Read>{
  'CameraCapabilities': (j) => CameraCapabilities.fromJson(j).toJson(),
  'MountCapabilities': (j) => MountCapabilities.fromJson(j).toJson(),
  'FocuserCapabilities': (j) => FocuserCapabilities.fromJson(j).toJson(),
  'FilterWheelCapabilities': (j) =>
      FilterWheelCapabilities.fromJson(j).toJson(),
  'RotatorCapabilities': (j) => RotatorCapabilities.fromJson(j).toJson(),
  'DomeCapabilities': (j) => DomeCapabilities.fromJson(j).toJson(),
  'CameraStatus': (j) => CameraStatus.fromJson(j).toJson(),
  'MountStatus': (j) => MountStatus.fromJson(j).toJson(),
  'FocuserStatus': (j) => FocuserStatus.fromJson(j).toJson(),
  'FilterWheelStatus': (j) => FilterWheelStatus.fromJson(j).toJson(),
  'RotatorStatus': (j) => RotatorStatus.fromJson(j).toJson(),
};

final _inputs = <String, List<Map<String, dynamic>>>{
  'CameraCapabilities': [
    {},
    {
      'maxWidth': 4144,
      'maxHeight': 2822,
      'bitDepth': 14,
      'hasShutter': true,
      'canSetCcdTemperature': true,
      'canSetCooler': true,
      'canGetCoolerPower': true,
      'canBin': true,
      'maxBinX': 4,
      'maxBinY': 3,
      'canAsymmetricBin': true,
      'canSetGain': true,
      'gainMin': 0,
      'gainMax': 570,
      'isoSpeeds': [100, 200],
      'canSetOffset': true,
      'offsetMin': 1,
      'offsetMax': 80,
      'canAbortExposure': true,
      'canStopExposure': true,
      'canSubframe': true,
      'pixelSizeX': 4,
      'pixelSizeY': 4.63,
      'isColor': true,
      'bayerPattern': 'RGGB',
      'sensorType': 'CMOS',
      'hasFastReadout': true,
      'readoutModes': ['Normal', 'Fast'],
      'exposureMin': 0.001,
      'exposureMax': 3600,
      'ccdTemperature': -9.5,
      'setCcdTemperature': -10,
      'coolerPower': 41,
      'coolerOn': true,
      'coolerMinTempC': -40,
      'coolerMaxTempC': 30,
    },
  ],
  'MountCapabilities': [
    {},
    {
      'canSlew': true,
      'canSlewAsync': true,
      'canSync': true,
      'canPark': true,
      'canUnpark': true,
      'canSetPark': true,
      'canPulseGuide': true,
      'canGetSideOfPier': true,
      'canSetSideOfPier': true,
      'canSetTracking': true,
      'canSetTrackingRate': true,
      'supportedTrackingRates': ['sidereal', 'Lunar', 'KING', 'warp', 'custom'],
      'isEquatorial': true,
      'supportsAltAz': true,
      'canGetPointingState': true,
      'canFindHome': true,
      'tracking': false,
      'trackingRate': 'Solar',
      'canAbortSlew': true,
      'maxSlewRate': 4,
      'canMoveAxis': true,
      'axisCount': 3,
      'minPulseGuideMs': 10,
      'maxPulseGuideMs': 5000.5,
    },
    {'trackingRate': 'warp', 'supportedTrackingRates': []},
  ],
  'FocuserCapabilities': [
    {},
    {
      'maxPosition': 60000,
      'maxIncrement': 1000,
      'stepSize': 3,
      'absolute': true,
      'tempCompAvailable': true,
      'tempComp': true,
      'temperature': 4.5,
      'isMoving': true,
      'position': 12000,
      'canHalt': true,
      'canReverse': true,
      'reverse': false,
    },
  ],
  'FilterWheelCapabilities': [
    {},
    {
      'positionCount': 7,
      'currentPosition': 2,
      'filterNames': ['L', 'R', 'G'],
      'focusOffsets': [0, 10, -5],
      'isMoving': true,
      'canSetFilterNames': true,
      'canSetFocusOffsets': true,
    },
  ],
  'RotatorCapabilities': [
    {},
    {
      'canReverse': true,
      'reverse': true,
      'stepSize': 0.1,
      'isMoving': true,
      'mechanicalPosition': 90,
      'position': 91.5,
      'canMoveAbsolute': true,
      'canHalt': true,
      'canSync': true,
      'minAngleDeg': 0,
      'maxAngleDeg': 360,
    },
  ],
  'DomeCapabilities': [
    {},
    {
      'canSetAzimuth': true,
      'canPark': true,
      'canFindHome': true,
      'canSetShutter': true,
      'canSyncAzimuth': true,
      'canSlave': true,
      'canAbort': true,
      'slewing': true,
      'atHome': true,
      'atPark': true,
      'slaved': true,
      'azimuth': 270,
      'shutterStatus': 'open',
    },
    {
      'slewing': 'yes',
      'atHome': 1,
      'atPark': null,
      'slaved': false,
      'shutterStatus': 'Open',
    },
  ],
  'CameraStatus': [
    {},
    {
      'connected': true,
      'state': 'exposing',
      'sensorTemp': -9.5,
      'coolerPower': 41,
      'targetTemp': -10,
      'coolerOn': false,
      'gain': 120,
      'offset': 30,
      'binX': 2,
      'binY': 3,
      'sensorWidth': 4144,
      'sensorHeight': 2822,
      'pixelSizeX': 4,
      'pixelSizeY': 4.64,
      'maxAdu': 16383,
      'saturationAdu': 15000,
      'canCool': true,
      'canSetGain': true,
      'canSetOffset': true,
    },
    {'state': 'DOWNLOAD'},
    {'state': 'warp'},
  ],
  'MountStatus': [
    {},
    {
      'connected': true,
      'tracking': true,
      'slewing': true,
      'parked': true,
      'atHome': true,
      'sideOfPier': 'west',
      'rightAscension': 5,
      'declination': -12.25,
      'altitude': 0,
      'azimuth': 181,
      'siderealTime': 6.75,
      'trackingRate': 'lunar',
      'canPark': true,
      'canSlew': true,
      'canSync': true,
      'canPulseGuide': true,
      'canSetTrackingRate': true,
      'availability': {'altitude': 'available', 'atHome': 'unsupported'},
    },
    {
      'sideOfPier': 'EAST',
      'trackingRate': 'KING',
      'availability': {'altitude': 3},
    },
    {'sideOfPier': 'north', 'trackingRate': 'warp'},
  ],
  'FocuserStatus': [
    {},
    {
      'connected': true,
      'position': 12000,
      'moving': true,
      'temperature': 4,
      'maxPosition': 60000,
      'stepSize': 3,
      'isAbsolute': true,
      'hasTemperature': false,
    },
    {'temperature': 4.5},
    {'temperature': null, 'hasTemperature': true},
  ],
  'FilterWheelStatus': [
    {},
    {
      'connected': true,
      'position': 2,
      'moving': true,
      'filterCount': 3,
      'filterNames': ['L', 'R', 'G'],
    },
  ],
  'RotatorStatus': [
    {},
    {
      'connected': true,
      'position': 91.5,
      'moving': true,
      'mechanicalPosition': 90,
      'isMoving': true,
      'canReverse': true,
    },
    {'position': 45},
  ],
};

const _expected = <String, List<String>>{
  'CameraCapabilities': [
    r'{"bayerPattern":null,"bitDepth":16,"canAbortExposure":false,"canAsymmetricBin":false,"canBin":false,"canGetCoolerPower":false,"canSetCcdTemperature":false,"canSetCooler":false,"canSetGain":false,"canSetOffset":false,"canStopExposure":false,"canSubframe":false,"ccdTemperature":null,"coolerMaxTempC":null,"coolerMinTempC":null,"coolerOn":null,"coolerPower":null,"exposureMax":null,"exposureMin":null,"gainMax":null,"gainMin":null,"hasFastReadout":false,"hasShutter":false,"isColor":false,"isoSpeeds":[],"maxBinX":1,"maxBinY":1,"maxHeight":0,"maxWidth":0,"offsetMax":null,"offsetMin":null,"pixelSizeX":null,"pixelSizeY":null,"readoutModes":[],"sensorType":null,"setCcdTemperature":null}',
    r'{"bayerPattern":"RGGB","bitDepth":14,"canAbortExposure":true,"canAsymmetricBin":true,"canBin":true,"canGetCoolerPower":true,"canSetCcdTemperature":true,"canSetCooler":true,"canSetGain":true,"canSetOffset":true,"canStopExposure":true,"canSubframe":true,"ccdTemperature":-9.5,"coolerMaxTempC":30.0,"coolerMinTempC":-40.0,"coolerOn":true,"coolerPower":41.0,"exposureMax":3600.0,"exposureMin":0.001,"gainMax":570,"gainMin":0,"hasFastReadout":true,"hasShutter":true,"isColor":true,"isoSpeeds":[100,200],"maxBinX":4,"maxBinY":3,"maxHeight":2822,"maxWidth":4144,"offsetMax":80,"offsetMin":1,"pixelSizeX":4.0,"pixelSizeY":4.63,"readoutModes":["Normal","Fast"],"sensorType":"CMOS","setCcdTemperature":-10.0}',
  ],
  'MountCapabilities': [
    r'{"axisCount":2,"canAbortSlew":false,"canFindHome":false,"canGetPointingState":false,"canGetSideOfPier":false,"canMoveAxis":false,"canPark":false,"canPulseGuide":false,"canSetPark":false,"canSetSideOfPier":false,"canSetTracking":false,"canSetTrackingRate":false,"canSlew":false,"canSlewAsync":false,"canSync":false,"canUnpark":false,"isEquatorial":false,"maxPulseGuideMs":null,"maxSlewRate":null,"minPulseGuideMs":null,"supportedTrackingRates":[],"supportsAltAz":false,"tracking":null,"trackingRate":null}',
    r'{"axisCount":3,"canAbortSlew":true,"canFindHome":true,"canGetPointingState":true,"canGetSideOfPier":true,"canMoveAxis":true,"canPark":true,"canPulseGuide":true,"canSetPark":true,"canSetSideOfPier":true,"canSetTracking":true,"canSetTrackingRate":true,"canSlew":true,"canSlewAsync":true,"canSync":true,"canUnpark":true,"isEquatorial":true,"maxPulseGuideMs":5000.5,"maxSlewRate":4.0,"minPulseGuideMs":10.0,"supportedTrackingRates":["sidereal","lunar","king","sidereal","custom"],"supportsAltAz":true,"tracking":false,"trackingRate":"solar"}',
    r'{"axisCount":2,"canAbortSlew":false,"canFindHome":false,"canGetPointingState":false,"canGetSideOfPier":false,"canMoveAxis":false,"canPark":false,"canPulseGuide":false,"canSetPark":false,"canSetSideOfPier":false,"canSetTracking":false,"canSetTrackingRate":false,"canSlew":false,"canSlewAsync":false,"canSync":false,"canUnpark":false,"isEquatorial":false,"maxPulseGuideMs":null,"maxSlewRate":null,"minPulseGuideMs":null,"supportedTrackingRates":[],"supportsAltAz":false,"tracking":null,"trackingRate":null}',
  ],
  'FocuserCapabilities': [
    r'{"absolute":false,"canHalt":false,"canReverse":false,"isMoving":false,"maxIncrement":0,"maxPosition":0,"position":null,"reverse":null,"stepSize":null,"tempComp":false,"tempCompAvailable":false,"temperature":null}',
    r'{"absolute":true,"canHalt":true,"canReverse":true,"isMoving":true,"maxIncrement":1000,"maxPosition":60000,"position":12000,"reverse":false,"stepSize":3.0,"tempComp":true,"tempCompAvailable":true,"temperature":4.5}',
  ],
  'FilterWheelCapabilities': [
    r'{"canSetFilterNames":false,"canSetFocusOffsets":false,"currentPosition":null,"filterNames":[],"focusOffsets":[],"isMoving":false,"positionCount":0}',
    r'{"canSetFilterNames":true,"canSetFocusOffsets":true,"currentPosition":2,"filterNames":["L","R","G"],"focusOffsets":[0,10,-5],"isMoving":true,"positionCount":7}',
  ],
  'RotatorCapabilities': [
    r'{"canHalt":false,"canMoveAbsolute":false,"canReverse":false,"canSync":false,"isMoving":false,"maxAngleDeg":null,"mechanicalPosition":null,"minAngleDeg":null,"position":null,"reverse":false,"stepSize":null}',
    r'{"canHalt":true,"canMoveAbsolute":true,"canReverse":true,"canSync":true,"isMoving":true,"maxAngleDeg":360.0,"mechanicalPosition":90.0,"minAngleDeg":0.0,"position":91.5,"reverse":true,"stepSize":0.1}',
  ],
  'DomeCapabilities': [
    r'{"atHome":false,"atPark":false,"azimuth":null,"canAbort":false,"canFindHome":false,"canPark":false,"canSetAzimuth":false,"canSetShutter":false,"canSlave":false,"canSyncAzimuth":false,"shutterStatus":"unknown","slaved":false,"slewing":false}',
    r'{"atHome":true,"atPark":true,"azimuth":270.0,"canAbort":true,"canFindHome":true,"canPark":true,"canSetAzimuth":true,"canSetShutter":true,"canSlave":true,"canSyncAzimuth":true,"shutterStatus":"open","slaved":true,"slewing":true}',
    r'{"atHome":false,"atPark":false,"azimuth":null,"canAbort":false,"canFindHome":false,"canPark":false,"canSetAzimuth":false,"canSetShutter":false,"canSlave":false,"canSyncAzimuth":false,"shutterStatus":"unknown","slaved":false,"slewing":false}',
  ],
  'CameraStatus': [
    r'{"binX":1,"binY":1,"canCool":false,"canSetGain":false,"canSetOffset":false,"connected":false,"coolerOn":null,"coolerPower":null,"gain":null,"maxAdu":65535,"offset":null,"pixelSizeX":0.0,"pixelSizeY":0.0,"saturationAdu":null,"sensorHeight":0,"sensorTemp":null,"sensorWidth":0,"state":"idle","targetTemp":null}',
    r'{"binX":2,"binY":3,"canCool":true,"canSetGain":true,"canSetOffset":true,"connected":true,"coolerOn":false,"coolerPower":41.0,"gain":120,"maxAdu":16383,"offset":30,"pixelSizeX":4.0,"pixelSizeY":4.64,"saturationAdu":15000,"sensorHeight":2822,"sensorTemp":-9.5,"sensorWidth":4144,"state":"exposing","targetTemp":-10.0}',
    r'{"binX":1,"binY":1,"canCool":false,"canSetGain":false,"canSetOffset":false,"connected":false,"coolerOn":null,"coolerPower":null,"gain":null,"maxAdu":65535,"offset":null,"pixelSizeX":0.0,"pixelSizeY":0.0,"saturationAdu":null,"sensorHeight":0,"sensorTemp":null,"sensorWidth":0,"state":"download","targetTemp":null}',
    r'{"binX":1,"binY":1,"canCool":false,"canSetGain":false,"canSetOffset":false,"connected":false,"coolerOn":null,"coolerPower":null,"gain":null,"maxAdu":65535,"offset":null,"pixelSizeX":0.0,"pixelSizeY":0.0,"saturationAdu":null,"sensorHeight":0,"sensorTemp":null,"sensorWidth":0,"state":"idle","targetTemp":null}',
  ],
  'MountStatus': [
    r'{"altitude":null,"atHome":false,"availability":{},"azimuth":null,"canPark":false,"canPulseGuide":false,"canSetTrackingRate":false,"canSlew":false,"canSync":false,"connected":false,"declination":0.0,"parked":false,"rightAscension":0.0,"sideOfPier":"unknown","siderealTime":null,"slewing":false,"tracking":false,"trackingRate":null}',
    r'{"altitude":0.0,"atHome":true,"availability":{"altitude":"available","atHome":"unsupported"},"azimuth":181.0,"canPark":true,"canPulseGuide":true,"canSetTrackingRate":true,"canSlew":true,"canSync":true,"connected":true,"declination":-12.25,"parked":true,"rightAscension":5.0,"sideOfPier":"west","siderealTime":6.75,"slewing":true,"tracking":true,"trackingRate":"lunar"}',
    r'{"altitude":null,"atHome":false,"availability":{"altitude":"3"},"azimuth":null,"canPark":false,"canPulseGuide":false,"canSetTrackingRate":false,"canSlew":false,"canSync":false,"connected":false,"declination":0.0,"parked":false,"rightAscension":0.0,"sideOfPier":"east","siderealTime":null,"slewing":false,"tracking":false,"trackingRate":"king"}',
    r'{"altitude":null,"atHome":false,"availability":{},"azimuth":null,"canPark":false,"canPulseGuide":false,"canSetTrackingRate":false,"canSlew":false,"canSync":false,"connected":false,"declination":0.0,"parked":false,"rightAscension":0.0,"sideOfPier":"unknown","siderealTime":null,"slewing":false,"tracking":false,"trackingRate":null}',
  ],
  'FocuserStatus': [
    r'{"connected":false,"hasTemperature":false,"isAbsolute":false,"maxPosition":null,"moving":false,"position":0,"stepSize":null,"temperature":null}',
    r'{"connected":true,"hasTemperature":false,"isAbsolute":true,"maxPosition":60000,"moving":true,"position":12000,"stepSize":3.0,"temperature":4.0}',
    r'{"connected":false,"hasTemperature":true,"isAbsolute":false,"maxPosition":null,"moving":false,"position":0,"stepSize":null,"temperature":4.5}',
    r'{"connected":false,"hasTemperature":true,"isAbsolute":false,"maxPosition":null,"moving":false,"position":0,"stepSize":null,"temperature":null}',
  ],
  'FilterWheelStatus': [
    r'{"connected":false,"filterCount":0,"filterNames":[],"moving":false,"position":0}',
    r'{"connected":true,"filterCount":3,"filterNames":["L","R","G"],"moving":true,"position":2}',
  ],
  'RotatorStatus': [
    r'{"canReverse":false,"connected":false,"isMoving":false,"mechanicalPosition":0.0,"moving":false,"position":0.0}',
    r'{"canReverse":true,"connected":true,"isMoving":true,"mechanicalPosition":90.0,"moving":true,"position":91.5}',
    r'{"canReverse":false,"connected":false,"isMoving":false,"mechanicalPosition":45.0,"moving":false,"position":45.0}',
  ],
};

void main() {
  for (final name in _models.keys) {
    test('$name reads and writes its JSON', () {
      final inputs = _inputs[name]!;
      expect(inputs.length, _expected[name]!.length);
      for (var i = 0; i < inputs.length; i++) {
        expect(
          _sorted(_models[name]!(inputs[i])),
          _expected[name]![i],
          reason: '$name input $i: ${jsonEncode(inputs[i])}',
        );
      }
    });
  }
}

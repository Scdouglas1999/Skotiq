// GENERATED CODE - DO NOT MODIFY BY HAND
// coverage:ignore-file
// ignore_for_file: type=lint
// ignore_for_file: unused_element, deprecated_member_use, deprecated_member_use_from_same_package, use_function_type_syntax_for_parameters, unnecessary_const, avoid_init_to_null, invalid_override_different_default_values_named, prefer_expression_function_bodies, annotate_overrides, invalid_annotation_target, unnecessary_question_mark

part of 'sequencer.dart';

// **************************************************************************
// FreezedGenerator
// **************************************************************************

// dart format off
T _$identity<T>(T value) => value;
/// @nodoc
mixin _$FlipReport {





@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is FlipReport);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'FlipReport()';
}


}

/// @nodoc
class $FlipReportCopyWith<$Res>  {
$FlipReportCopyWith(FlipReport _, $Res Function(FlipReport) __);
}


/// Adds pattern-matching-related methods to [FlipReport].
extension FlipReportPatterns on FlipReport {
/// A variant of `map` that fallback to returning `orElse`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( FlipReport_Starting value)?  starting,TResult Function( FlipReport_StepStarted value)?  stepStarted,TResult Function( FlipReport_StepCompleted value)?  stepCompleted,TResult Function( FlipReport_StepFailed value)?  stepFailed,TResult Function( FlipReport_Progress value)?  progress,TResult Function( FlipReport_RetryScheduled value)?  retryScheduled,TResult Function( FlipReport_Completed value)?  completed,TResult Function( FlipReport_Failed value)?  failed,TResult Function( FlipReport_Aborted value)?  aborted,required TResult orElse(),}){
final _that = this;
switch (_that) {
case FlipReport_Starting() when starting != null:
return starting(_that);case FlipReport_StepStarted() when stepStarted != null:
return stepStarted(_that);case FlipReport_StepCompleted() when stepCompleted != null:
return stepCompleted(_that);case FlipReport_StepFailed() when stepFailed != null:
return stepFailed(_that);case FlipReport_Progress() when progress != null:
return progress(_that);case FlipReport_RetryScheduled() when retryScheduled != null:
return retryScheduled(_that);case FlipReport_Completed() when completed != null:
return completed(_that);case FlipReport_Failed() when failed != null:
return failed(_that);case FlipReport_Aborted() when aborted != null:
return aborted(_that);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// Callbacks receives the raw object, upcasted.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case final Subclass2 value:
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( FlipReport_Starting value)  starting,required TResult Function( FlipReport_StepStarted value)  stepStarted,required TResult Function( FlipReport_StepCompleted value)  stepCompleted,required TResult Function( FlipReport_StepFailed value)  stepFailed,required TResult Function( FlipReport_Progress value)  progress,required TResult Function( FlipReport_RetryScheduled value)  retryScheduled,required TResult Function( FlipReport_Completed value)  completed,required TResult Function( FlipReport_Failed value)  failed,required TResult Function( FlipReport_Aborted value)  aborted,}){
final _that = this;
switch (_that) {
case FlipReport_Starting():
return starting(_that);case FlipReport_StepStarted():
return stepStarted(_that);case FlipReport_StepCompleted():
return stepCompleted(_that);case FlipReport_StepFailed():
return stepFailed(_that);case FlipReport_Progress():
return progress(_that);case FlipReport_RetryScheduled():
return retryScheduled(_that);case FlipReport_Completed():
return completed(_that);case FlipReport_Failed():
return failed(_that);case FlipReport_Aborted():
return aborted(_that);}
}
/// A variant of `map` that fallback to returning `null`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( FlipReport_Starting value)?  starting,TResult? Function( FlipReport_StepStarted value)?  stepStarted,TResult? Function( FlipReport_StepCompleted value)?  stepCompleted,TResult? Function( FlipReport_StepFailed value)?  stepFailed,TResult? Function( FlipReport_Progress value)?  progress,TResult? Function( FlipReport_RetryScheduled value)?  retryScheduled,TResult? Function( FlipReport_Completed value)?  completed,TResult? Function( FlipReport_Failed value)?  failed,TResult? Function( FlipReport_Aborted value)?  aborted,}){
final _that = this;
switch (_that) {
case FlipReport_Starting() when starting != null:
return starting(_that);case FlipReport_StepStarted() when stepStarted != null:
return stepStarted(_that);case FlipReport_StepCompleted() when stepCompleted != null:
return stepCompleted(_that);case FlipReport_StepFailed() when stepFailed != null:
return stepFailed(_that);case FlipReport_Progress() when progress != null:
return progress(_that);case FlipReport_RetryScheduled() when retryScheduled != null:
return retryScheduled(_that);case FlipReport_Completed() when completed != null:
return completed(_that);case FlipReport_Failed() when failed != null:
return failed(_that);case FlipReport_Aborted() when aborted != null:
return aborted(_that);case _:
  return null;

}
}
/// A variant of `when` that fallback to an `orElse` callback.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function( String targetName,  PierSide fromPierSide,  double hourAngle)?  starting,TResult Function( String step,  int stepIndex,  int totalSteps)?  stepStarted,TResult Function( String step,  double? durationSecs)?  stepCompleted,TResult Function( String step,  String error)?  stepFailed,TResult Function( int percent)?  progress,TResult Function( int attempt,  int maxAttempts,  double delaySecs)?  retryScheduled,TResult Function( PierSide newPierSide,  double durationSecs)?  completed,TResult Function( String error,  String actionTaken)?  failed,TResult Function( String reason)?  aborted,required TResult orElse(),}) {final _that = this;
switch (_that) {
case FlipReport_Starting() when starting != null:
return starting(_that.targetName,_that.fromPierSide,_that.hourAngle);case FlipReport_StepStarted() when stepStarted != null:
return stepStarted(_that.step,_that.stepIndex,_that.totalSteps);case FlipReport_StepCompleted() when stepCompleted != null:
return stepCompleted(_that.step,_that.durationSecs);case FlipReport_StepFailed() when stepFailed != null:
return stepFailed(_that.step,_that.error);case FlipReport_Progress() when progress != null:
return progress(_that.percent);case FlipReport_RetryScheduled() when retryScheduled != null:
return retryScheduled(_that.attempt,_that.maxAttempts,_that.delaySecs);case FlipReport_Completed() when completed != null:
return completed(_that.newPierSide,_that.durationSecs);case FlipReport_Failed() when failed != null:
return failed(_that.error,_that.actionTaken);case FlipReport_Aborted() when aborted != null:
return aborted(_that.reason);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// As opposed to `map`, this offers destructuring.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case Subclass2(:final field2):
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function( String targetName,  PierSide fromPierSide,  double hourAngle)  starting,required TResult Function( String step,  int stepIndex,  int totalSteps)  stepStarted,required TResult Function( String step,  double? durationSecs)  stepCompleted,required TResult Function( String step,  String error)  stepFailed,required TResult Function( int percent)  progress,required TResult Function( int attempt,  int maxAttempts,  double delaySecs)  retryScheduled,required TResult Function( PierSide newPierSide,  double durationSecs)  completed,required TResult Function( String error,  String actionTaken)  failed,required TResult Function( String reason)  aborted,}) {final _that = this;
switch (_that) {
case FlipReport_Starting():
return starting(_that.targetName,_that.fromPierSide,_that.hourAngle);case FlipReport_StepStarted():
return stepStarted(_that.step,_that.stepIndex,_that.totalSteps);case FlipReport_StepCompleted():
return stepCompleted(_that.step,_that.durationSecs);case FlipReport_StepFailed():
return stepFailed(_that.step,_that.error);case FlipReport_Progress():
return progress(_that.percent);case FlipReport_RetryScheduled():
return retryScheduled(_that.attempt,_that.maxAttempts,_that.delaySecs);case FlipReport_Completed():
return completed(_that.newPierSide,_that.durationSecs);case FlipReport_Failed():
return failed(_that.error,_that.actionTaken);case FlipReport_Aborted():
return aborted(_that.reason);}
}
/// A variant of `when` that fallback to returning `null`
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function( String targetName,  PierSide fromPierSide,  double hourAngle)?  starting,TResult? Function( String step,  int stepIndex,  int totalSteps)?  stepStarted,TResult? Function( String step,  double? durationSecs)?  stepCompleted,TResult? Function( String step,  String error)?  stepFailed,TResult? Function( int percent)?  progress,TResult? Function( int attempt,  int maxAttempts,  double delaySecs)?  retryScheduled,TResult? Function( PierSide newPierSide,  double durationSecs)?  completed,TResult? Function( String error,  String actionTaken)?  failed,TResult? Function( String reason)?  aborted,}) {final _that = this;
switch (_that) {
case FlipReport_Starting() when starting != null:
return starting(_that.targetName,_that.fromPierSide,_that.hourAngle);case FlipReport_StepStarted() when stepStarted != null:
return stepStarted(_that.step,_that.stepIndex,_that.totalSteps);case FlipReport_StepCompleted() when stepCompleted != null:
return stepCompleted(_that.step,_that.durationSecs);case FlipReport_StepFailed() when stepFailed != null:
return stepFailed(_that.step,_that.error);case FlipReport_Progress() when progress != null:
return progress(_that.percent);case FlipReport_RetryScheduled() when retryScheduled != null:
return retryScheduled(_that.attempt,_that.maxAttempts,_that.delaySecs);case FlipReport_Completed() when completed != null:
return completed(_that.newPierSide,_that.durationSecs);case FlipReport_Failed() when failed != null:
return failed(_that.error,_that.actionTaken);case FlipReport_Aborted() when aborted != null:
return aborted(_that.reason);case _:
  return null;

}
}

}

/// @nodoc


class FlipReport_Starting extends FlipReport {
  const FlipReport_Starting({required this.targetName, required this.fromPierSide, required this.hourAngle}): super._();
  

 final  String targetName;
 final  PierSide fromPierSide;
 final  double hourAngle;

/// Create a copy of FlipReport
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$FlipReport_StartingCopyWith<FlipReport_Starting> get copyWith => _$FlipReport_StartingCopyWithImpl<FlipReport_Starting>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is FlipReport_Starting&&(identical(other.targetName, targetName) || other.targetName == targetName)&&(identical(other.fromPierSide, fromPierSide) || other.fromPierSide == fromPierSide)&&(identical(other.hourAngle, hourAngle) || other.hourAngle == hourAngle));
}


@override
int get hashCode => Object.hash(runtimeType,targetName,fromPierSide,hourAngle);

@override
String toString() {
  return 'FlipReport.starting(targetName: $targetName, fromPierSide: $fromPierSide, hourAngle: $hourAngle)';
}


}

/// @nodoc
abstract mixin class $FlipReport_StartingCopyWith<$Res> implements $FlipReportCopyWith<$Res> {
  factory $FlipReport_StartingCopyWith(FlipReport_Starting value, $Res Function(FlipReport_Starting) _then) = _$FlipReport_StartingCopyWithImpl;
@useResult
$Res call({
 String targetName, PierSide fromPierSide, double hourAngle
});




}
/// @nodoc
class _$FlipReport_StartingCopyWithImpl<$Res>
    implements $FlipReport_StartingCopyWith<$Res> {
  _$FlipReport_StartingCopyWithImpl(this._self, this._then);

  final FlipReport_Starting _self;
  final $Res Function(FlipReport_Starting) _then;

/// Create a copy of FlipReport
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? targetName = null,Object? fromPierSide = null,Object? hourAngle = null,}) {
  return _then(FlipReport_Starting(
targetName: null == targetName ? _self.targetName : targetName // ignore: cast_nullable_to_non_nullable
as String,fromPierSide: null == fromPierSide ? _self.fromPierSide : fromPierSide // ignore: cast_nullable_to_non_nullable
as PierSide,hourAngle: null == hourAngle ? _self.hourAngle : hourAngle // ignore: cast_nullable_to_non_nullable
as double,
  ));
}


}

/// @nodoc


class FlipReport_StepStarted extends FlipReport {
  const FlipReport_StepStarted({required this.step, required this.stepIndex, required this.totalSteps}): super._();
  

 final  String step;
 final  int stepIndex;
 final  int totalSteps;

/// Create a copy of FlipReport
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$FlipReport_StepStartedCopyWith<FlipReport_StepStarted> get copyWith => _$FlipReport_StepStartedCopyWithImpl<FlipReport_StepStarted>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is FlipReport_StepStarted&&(identical(other.step, step) || other.step == step)&&(identical(other.stepIndex, stepIndex) || other.stepIndex == stepIndex)&&(identical(other.totalSteps, totalSteps) || other.totalSteps == totalSteps));
}


@override
int get hashCode => Object.hash(runtimeType,step,stepIndex,totalSteps);

@override
String toString() {
  return 'FlipReport.stepStarted(step: $step, stepIndex: $stepIndex, totalSteps: $totalSteps)';
}


}

/// @nodoc
abstract mixin class $FlipReport_StepStartedCopyWith<$Res> implements $FlipReportCopyWith<$Res> {
  factory $FlipReport_StepStartedCopyWith(FlipReport_StepStarted value, $Res Function(FlipReport_StepStarted) _then) = _$FlipReport_StepStartedCopyWithImpl;
@useResult
$Res call({
 String step, int stepIndex, int totalSteps
});




}
/// @nodoc
class _$FlipReport_StepStartedCopyWithImpl<$Res>
    implements $FlipReport_StepStartedCopyWith<$Res> {
  _$FlipReport_StepStartedCopyWithImpl(this._self, this._then);

  final FlipReport_StepStarted _self;
  final $Res Function(FlipReport_StepStarted) _then;

/// Create a copy of FlipReport
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? step = null,Object? stepIndex = null,Object? totalSteps = null,}) {
  return _then(FlipReport_StepStarted(
step: null == step ? _self.step : step // ignore: cast_nullable_to_non_nullable
as String,stepIndex: null == stepIndex ? _self.stepIndex : stepIndex // ignore: cast_nullable_to_non_nullable
as int,totalSteps: null == totalSteps ? _self.totalSteps : totalSteps // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class FlipReport_StepCompleted extends FlipReport {
  const FlipReport_StepCompleted({required this.step, this.durationSecs}): super._();
  

 final  String step;
 final  double? durationSecs;

/// Create a copy of FlipReport
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$FlipReport_StepCompletedCopyWith<FlipReport_StepCompleted> get copyWith => _$FlipReport_StepCompletedCopyWithImpl<FlipReport_StepCompleted>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is FlipReport_StepCompleted&&(identical(other.step, step) || other.step == step)&&(identical(other.durationSecs, durationSecs) || other.durationSecs == durationSecs));
}


@override
int get hashCode => Object.hash(runtimeType,step,durationSecs);

@override
String toString() {
  return 'FlipReport.stepCompleted(step: $step, durationSecs: $durationSecs)';
}


}

/// @nodoc
abstract mixin class $FlipReport_StepCompletedCopyWith<$Res> implements $FlipReportCopyWith<$Res> {
  factory $FlipReport_StepCompletedCopyWith(FlipReport_StepCompleted value, $Res Function(FlipReport_StepCompleted) _then) = _$FlipReport_StepCompletedCopyWithImpl;
@useResult
$Res call({
 String step, double? durationSecs
});




}
/// @nodoc
class _$FlipReport_StepCompletedCopyWithImpl<$Res>
    implements $FlipReport_StepCompletedCopyWith<$Res> {
  _$FlipReport_StepCompletedCopyWithImpl(this._self, this._then);

  final FlipReport_StepCompleted _self;
  final $Res Function(FlipReport_StepCompleted) _then;

/// Create a copy of FlipReport
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? step = null,Object? durationSecs = freezed,}) {
  return _then(FlipReport_StepCompleted(
step: null == step ? _self.step : step // ignore: cast_nullable_to_non_nullable
as String,durationSecs: freezed == durationSecs ? _self.durationSecs : durationSecs // ignore: cast_nullable_to_non_nullable
as double?,
  ));
}


}

/// @nodoc


class FlipReport_StepFailed extends FlipReport {
  const FlipReport_StepFailed({required this.step, required this.error}): super._();
  

 final  String step;
 final  String error;

/// Create a copy of FlipReport
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$FlipReport_StepFailedCopyWith<FlipReport_StepFailed> get copyWith => _$FlipReport_StepFailedCopyWithImpl<FlipReport_StepFailed>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is FlipReport_StepFailed&&(identical(other.step, step) || other.step == step)&&(identical(other.error, error) || other.error == error));
}


@override
int get hashCode => Object.hash(runtimeType,step,error);

@override
String toString() {
  return 'FlipReport.stepFailed(step: $step, error: $error)';
}


}

/// @nodoc
abstract mixin class $FlipReport_StepFailedCopyWith<$Res> implements $FlipReportCopyWith<$Res> {
  factory $FlipReport_StepFailedCopyWith(FlipReport_StepFailed value, $Res Function(FlipReport_StepFailed) _then) = _$FlipReport_StepFailedCopyWithImpl;
@useResult
$Res call({
 String step, String error
});




}
/// @nodoc
class _$FlipReport_StepFailedCopyWithImpl<$Res>
    implements $FlipReport_StepFailedCopyWith<$Res> {
  _$FlipReport_StepFailedCopyWithImpl(this._self, this._then);

  final FlipReport_StepFailed _self;
  final $Res Function(FlipReport_StepFailed) _then;

/// Create a copy of FlipReport
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? step = null,Object? error = null,}) {
  return _then(FlipReport_StepFailed(
step: null == step ? _self.step : step // ignore: cast_nullable_to_non_nullable
as String,error: null == error ? _self.error : error // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class FlipReport_Progress extends FlipReport {
  const FlipReport_Progress({required this.percent}): super._();
  

 final  int percent;

/// Create a copy of FlipReport
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$FlipReport_ProgressCopyWith<FlipReport_Progress> get copyWith => _$FlipReport_ProgressCopyWithImpl<FlipReport_Progress>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is FlipReport_Progress&&(identical(other.percent, percent) || other.percent == percent));
}


@override
int get hashCode => Object.hash(runtimeType,percent);

@override
String toString() {
  return 'FlipReport.progress(percent: $percent)';
}


}

/// @nodoc
abstract mixin class $FlipReport_ProgressCopyWith<$Res> implements $FlipReportCopyWith<$Res> {
  factory $FlipReport_ProgressCopyWith(FlipReport_Progress value, $Res Function(FlipReport_Progress) _then) = _$FlipReport_ProgressCopyWithImpl;
@useResult
$Res call({
 int percent
});




}
/// @nodoc
class _$FlipReport_ProgressCopyWithImpl<$Res>
    implements $FlipReport_ProgressCopyWith<$Res> {
  _$FlipReport_ProgressCopyWithImpl(this._self, this._then);

  final FlipReport_Progress _self;
  final $Res Function(FlipReport_Progress) _then;

/// Create a copy of FlipReport
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? percent = null,}) {
  return _then(FlipReport_Progress(
percent: null == percent ? _self.percent : percent // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class FlipReport_RetryScheduled extends FlipReport {
  const FlipReport_RetryScheduled({required this.attempt, required this.maxAttempts, required this.delaySecs}): super._();
  

 final  int attempt;
 final  int maxAttempts;
 final  double delaySecs;

/// Create a copy of FlipReport
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$FlipReport_RetryScheduledCopyWith<FlipReport_RetryScheduled> get copyWith => _$FlipReport_RetryScheduledCopyWithImpl<FlipReport_RetryScheduled>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is FlipReport_RetryScheduled&&(identical(other.attempt, attempt) || other.attempt == attempt)&&(identical(other.maxAttempts, maxAttempts) || other.maxAttempts == maxAttempts)&&(identical(other.delaySecs, delaySecs) || other.delaySecs == delaySecs));
}


@override
int get hashCode => Object.hash(runtimeType,attempt,maxAttempts,delaySecs);

@override
String toString() {
  return 'FlipReport.retryScheduled(attempt: $attempt, maxAttempts: $maxAttempts, delaySecs: $delaySecs)';
}


}

/// @nodoc
abstract mixin class $FlipReport_RetryScheduledCopyWith<$Res> implements $FlipReportCopyWith<$Res> {
  factory $FlipReport_RetryScheduledCopyWith(FlipReport_RetryScheduled value, $Res Function(FlipReport_RetryScheduled) _then) = _$FlipReport_RetryScheduledCopyWithImpl;
@useResult
$Res call({
 int attempt, int maxAttempts, double delaySecs
});




}
/// @nodoc
class _$FlipReport_RetryScheduledCopyWithImpl<$Res>
    implements $FlipReport_RetryScheduledCopyWith<$Res> {
  _$FlipReport_RetryScheduledCopyWithImpl(this._self, this._then);

  final FlipReport_RetryScheduled _self;
  final $Res Function(FlipReport_RetryScheduled) _then;

/// Create a copy of FlipReport
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? attempt = null,Object? maxAttempts = null,Object? delaySecs = null,}) {
  return _then(FlipReport_RetryScheduled(
attempt: null == attempt ? _self.attempt : attempt // ignore: cast_nullable_to_non_nullable
as int,maxAttempts: null == maxAttempts ? _self.maxAttempts : maxAttempts // ignore: cast_nullable_to_non_nullable
as int,delaySecs: null == delaySecs ? _self.delaySecs : delaySecs // ignore: cast_nullable_to_non_nullable
as double,
  ));
}


}

/// @nodoc


class FlipReport_Completed extends FlipReport {
  const FlipReport_Completed({required this.newPierSide, required this.durationSecs}): super._();
  

 final  PierSide newPierSide;
 final  double durationSecs;

/// Create a copy of FlipReport
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$FlipReport_CompletedCopyWith<FlipReport_Completed> get copyWith => _$FlipReport_CompletedCopyWithImpl<FlipReport_Completed>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is FlipReport_Completed&&(identical(other.newPierSide, newPierSide) || other.newPierSide == newPierSide)&&(identical(other.durationSecs, durationSecs) || other.durationSecs == durationSecs));
}


@override
int get hashCode => Object.hash(runtimeType,newPierSide,durationSecs);

@override
String toString() {
  return 'FlipReport.completed(newPierSide: $newPierSide, durationSecs: $durationSecs)';
}


}

/// @nodoc
abstract mixin class $FlipReport_CompletedCopyWith<$Res> implements $FlipReportCopyWith<$Res> {
  factory $FlipReport_CompletedCopyWith(FlipReport_Completed value, $Res Function(FlipReport_Completed) _then) = _$FlipReport_CompletedCopyWithImpl;
@useResult
$Res call({
 PierSide newPierSide, double durationSecs
});




}
/// @nodoc
class _$FlipReport_CompletedCopyWithImpl<$Res>
    implements $FlipReport_CompletedCopyWith<$Res> {
  _$FlipReport_CompletedCopyWithImpl(this._self, this._then);

  final FlipReport_Completed _self;
  final $Res Function(FlipReport_Completed) _then;

/// Create a copy of FlipReport
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? newPierSide = null,Object? durationSecs = null,}) {
  return _then(FlipReport_Completed(
newPierSide: null == newPierSide ? _self.newPierSide : newPierSide // ignore: cast_nullable_to_non_nullable
as PierSide,durationSecs: null == durationSecs ? _self.durationSecs : durationSecs // ignore: cast_nullable_to_non_nullable
as double,
  ));
}


}

/// @nodoc


class FlipReport_Failed extends FlipReport {
  const FlipReport_Failed({required this.error, required this.actionTaken}): super._();
  

 final  String error;
 final  String actionTaken;

/// Create a copy of FlipReport
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$FlipReport_FailedCopyWith<FlipReport_Failed> get copyWith => _$FlipReport_FailedCopyWithImpl<FlipReport_Failed>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is FlipReport_Failed&&(identical(other.error, error) || other.error == error)&&(identical(other.actionTaken, actionTaken) || other.actionTaken == actionTaken));
}


@override
int get hashCode => Object.hash(runtimeType,error,actionTaken);

@override
String toString() {
  return 'FlipReport.failed(error: $error, actionTaken: $actionTaken)';
}


}

/// @nodoc
abstract mixin class $FlipReport_FailedCopyWith<$Res> implements $FlipReportCopyWith<$Res> {
  factory $FlipReport_FailedCopyWith(FlipReport_Failed value, $Res Function(FlipReport_Failed) _then) = _$FlipReport_FailedCopyWithImpl;
@useResult
$Res call({
 String error, String actionTaken
});




}
/// @nodoc
class _$FlipReport_FailedCopyWithImpl<$Res>
    implements $FlipReport_FailedCopyWith<$Res> {
  _$FlipReport_FailedCopyWithImpl(this._self, this._then);

  final FlipReport_Failed _self;
  final $Res Function(FlipReport_Failed) _then;

/// Create a copy of FlipReport
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? error = null,Object? actionTaken = null,}) {
  return _then(FlipReport_Failed(
error: null == error ? _self.error : error // ignore: cast_nullable_to_non_nullable
as String,actionTaken: null == actionTaken ? _self.actionTaken : actionTaken // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class FlipReport_Aborted extends FlipReport {
  const FlipReport_Aborted({required this.reason}): super._();
  

 final  String reason;

/// Create a copy of FlipReport
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$FlipReport_AbortedCopyWith<FlipReport_Aborted> get copyWith => _$FlipReport_AbortedCopyWithImpl<FlipReport_Aborted>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is FlipReport_Aborted&&(identical(other.reason, reason) || other.reason == reason));
}


@override
int get hashCode => Object.hash(runtimeType,reason);

@override
String toString() {
  return 'FlipReport.aborted(reason: $reason)';
}


}

/// @nodoc
abstract mixin class $FlipReport_AbortedCopyWith<$Res> implements $FlipReportCopyWith<$Res> {
  factory $FlipReport_AbortedCopyWith(FlipReport_Aborted value, $Res Function(FlipReport_Aborted) _then) = _$FlipReport_AbortedCopyWithImpl;
@useResult
$Res call({
 String reason
});




}
/// @nodoc
class _$FlipReport_AbortedCopyWithImpl<$Res>
    implements $FlipReport_AbortedCopyWith<$Res> {
  _$FlipReport_AbortedCopyWithImpl(this._self, this._then);

  final FlipReport_Aborted _self;
  final $Res Function(FlipReport_Aborted) _then;

/// Create a copy of FlipReport
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? reason = null,}) {
  return _then(FlipReport_Aborted(
reason: null == reason ? _self.reason : reason // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc
mixin _$InstructionProgressDetail {





@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is InstructionProgressDetail);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'InstructionProgressDetail()';
}


}

/// @nodoc
class $InstructionProgressDetailCopyWith<$Res>  {
$InstructionProgressDetailCopyWith(InstructionProgressDetail _, $Res Function(InstructionProgressDetail) __);
}


/// Adds pattern-matching-related methods to [InstructionProgressDetail].
extension InstructionProgressDetailPatterns on InstructionProgressDetail {
/// A variant of `map` that fallback to returning `orElse`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( InstructionProgressDetail_Generic value)?  generic,TResult Function( InstructionProgressDetail_Exposure value)?  exposure,TResult Function( InstructionProgressDetail_Filter value)?  filter,TResult Function( InstructionProgressDetail_TargetWaiting value)?  targetWaiting,TResult Function( InstructionProgressDetail_FlipHold value)?  flipHold,TResult Function( InstructionProgressDetail_Center value)?  center,TResult Function( InstructionProgressDetail_Autofocus value)?  autofocus,TResult Function( InstructionProgressDetail_Thermal value)?  thermal,TResult Function( InstructionProgressDetail_MeridianFlipRetry value)?  meridianFlipRetry,TResult Function( InstructionProgressDetail_SmartExposure value)?  smartExposure,TResult Function( InstructionProgressDetail_ExposureAdjusted value)?  exposureAdjusted,TResult Function( InstructionProgressDetail_MeridianFlip value)?  meridianFlip,TResult Function( InstructionProgressDetail_PolarAlignment value)?  polarAlignment,TResult Function( InstructionProgressDetail_FrameAccepted value)?  frameAccepted,TResult Function( InstructionProgressDetail_FrameRejected value)?  frameRejected,TResult Function( InstructionProgressDetail_Scheduler value)?  scheduler,TResult Function( InstructionProgressDetail_IntegrationBudget value)?  integrationBudget,TResult Function( InstructionProgressDetail_PluginNode value)?  pluginNode,TResult Function( InstructionProgressDetail_PhotometryFrame value)?  photometryFrame,TResult Function( InstructionProgressDetail_PhotometryCadenceBroken value)?  photometryCadenceBroken,TResult Function( InstructionProgressDetail_PhotometrySummary value)?  photometrySummary,required TResult orElse(),}){
final _that = this;
switch (_that) {
case InstructionProgressDetail_Generic() when generic != null:
return generic(_that);case InstructionProgressDetail_Exposure() when exposure != null:
return exposure(_that);case InstructionProgressDetail_Filter() when filter != null:
return filter(_that);case InstructionProgressDetail_TargetWaiting() when targetWaiting != null:
return targetWaiting(_that);case InstructionProgressDetail_FlipHold() when flipHold != null:
return flipHold(_that);case InstructionProgressDetail_Center() when center != null:
return center(_that);case InstructionProgressDetail_Autofocus() when autofocus != null:
return autofocus(_that);case InstructionProgressDetail_Thermal() when thermal != null:
return thermal(_that);case InstructionProgressDetail_MeridianFlipRetry() when meridianFlipRetry != null:
return meridianFlipRetry(_that);case InstructionProgressDetail_SmartExposure() when smartExposure != null:
return smartExposure(_that);case InstructionProgressDetail_ExposureAdjusted() when exposureAdjusted != null:
return exposureAdjusted(_that);case InstructionProgressDetail_MeridianFlip() when meridianFlip != null:
return meridianFlip(_that);case InstructionProgressDetail_PolarAlignment() when polarAlignment != null:
return polarAlignment(_that);case InstructionProgressDetail_FrameAccepted() when frameAccepted != null:
return frameAccepted(_that);case InstructionProgressDetail_FrameRejected() when frameRejected != null:
return frameRejected(_that);case InstructionProgressDetail_Scheduler() when scheduler != null:
return scheduler(_that);case InstructionProgressDetail_IntegrationBudget() when integrationBudget != null:
return integrationBudget(_that);case InstructionProgressDetail_PluginNode() when pluginNode != null:
return pluginNode(_that);case InstructionProgressDetail_PhotometryFrame() when photometryFrame != null:
return photometryFrame(_that);case InstructionProgressDetail_PhotometryCadenceBroken() when photometryCadenceBroken != null:
return photometryCadenceBroken(_that);case InstructionProgressDetail_PhotometrySummary() when photometrySummary != null:
return photometrySummary(_that);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// Callbacks receives the raw object, upcasted.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case final Subclass2 value:
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( InstructionProgressDetail_Generic value)  generic,required TResult Function( InstructionProgressDetail_Exposure value)  exposure,required TResult Function( InstructionProgressDetail_Filter value)  filter,required TResult Function( InstructionProgressDetail_TargetWaiting value)  targetWaiting,required TResult Function( InstructionProgressDetail_FlipHold value)  flipHold,required TResult Function( InstructionProgressDetail_Center value)  center,required TResult Function( InstructionProgressDetail_Autofocus value)  autofocus,required TResult Function( InstructionProgressDetail_Thermal value)  thermal,required TResult Function( InstructionProgressDetail_MeridianFlipRetry value)  meridianFlipRetry,required TResult Function( InstructionProgressDetail_SmartExposure value)  smartExposure,required TResult Function( InstructionProgressDetail_ExposureAdjusted value)  exposureAdjusted,required TResult Function( InstructionProgressDetail_MeridianFlip value)  meridianFlip,required TResult Function( InstructionProgressDetail_PolarAlignment value)  polarAlignment,required TResult Function( InstructionProgressDetail_FrameAccepted value)  frameAccepted,required TResult Function( InstructionProgressDetail_FrameRejected value)  frameRejected,required TResult Function( InstructionProgressDetail_Scheduler value)  scheduler,required TResult Function( InstructionProgressDetail_IntegrationBudget value)  integrationBudget,required TResult Function( InstructionProgressDetail_PluginNode value)  pluginNode,required TResult Function( InstructionProgressDetail_PhotometryFrame value)  photometryFrame,required TResult Function( InstructionProgressDetail_PhotometryCadenceBroken value)  photometryCadenceBroken,required TResult Function( InstructionProgressDetail_PhotometrySummary value)  photometrySummary,}){
final _that = this;
switch (_that) {
case InstructionProgressDetail_Generic():
return generic(_that);case InstructionProgressDetail_Exposure():
return exposure(_that);case InstructionProgressDetail_Filter():
return filter(_that);case InstructionProgressDetail_TargetWaiting():
return targetWaiting(_that);case InstructionProgressDetail_FlipHold():
return flipHold(_that);case InstructionProgressDetail_Center():
return center(_that);case InstructionProgressDetail_Autofocus():
return autofocus(_that);case InstructionProgressDetail_Thermal():
return thermal(_that);case InstructionProgressDetail_MeridianFlipRetry():
return meridianFlipRetry(_that);case InstructionProgressDetail_SmartExposure():
return smartExposure(_that);case InstructionProgressDetail_ExposureAdjusted():
return exposureAdjusted(_that);case InstructionProgressDetail_MeridianFlip():
return meridianFlip(_that);case InstructionProgressDetail_PolarAlignment():
return polarAlignment(_that);case InstructionProgressDetail_FrameAccepted():
return frameAccepted(_that);case InstructionProgressDetail_FrameRejected():
return frameRejected(_that);case InstructionProgressDetail_Scheduler():
return scheduler(_that);case InstructionProgressDetail_IntegrationBudget():
return integrationBudget(_that);case InstructionProgressDetail_PluginNode():
return pluginNode(_that);case InstructionProgressDetail_PhotometryFrame():
return photometryFrame(_that);case InstructionProgressDetail_PhotometryCadenceBroken():
return photometryCadenceBroken(_that);case InstructionProgressDetail_PhotometrySummary():
return photometrySummary(_that);}
}
/// A variant of `map` that fallback to returning `null`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( InstructionProgressDetail_Generic value)?  generic,TResult? Function( InstructionProgressDetail_Exposure value)?  exposure,TResult? Function( InstructionProgressDetail_Filter value)?  filter,TResult? Function( InstructionProgressDetail_TargetWaiting value)?  targetWaiting,TResult? Function( InstructionProgressDetail_FlipHold value)?  flipHold,TResult? Function( InstructionProgressDetail_Center value)?  center,TResult? Function( InstructionProgressDetail_Autofocus value)?  autofocus,TResult? Function( InstructionProgressDetail_Thermal value)?  thermal,TResult? Function( InstructionProgressDetail_MeridianFlipRetry value)?  meridianFlipRetry,TResult? Function( InstructionProgressDetail_SmartExposure value)?  smartExposure,TResult? Function( InstructionProgressDetail_ExposureAdjusted value)?  exposureAdjusted,TResult? Function( InstructionProgressDetail_MeridianFlip value)?  meridianFlip,TResult? Function( InstructionProgressDetail_PolarAlignment value)?  polarAlignment,TResult? Function( InstructionProgressDetail_FrameAccepted value)?  frameAccepted,TResult? Function( InstructionProgressDetail_FrameRejected value)?  frameRejected,TResult? Function( InstructionProgressDetail_Scheduler value)?  scheduler,TResult? Function( InstructionProgressDetail_IntegrationBudget value)?  integrationBudget,TResult? Function( InstructionProgressDetail_PluginNode value)?  pluginNode,TResult? Function( InstructionProgressDetail_PhotometryFrame value)?  photometryFrame,TResult? Function( InstructionProgressDetail_PhotometryCadenceBroken value)?  photometryCadenceBroken,TResult? Function( InstructionProgressDetail_PhotometrySummary value)?  photometrySummary,}){
final _that = this;
switch (_that) {
case InstructionProgressDetail_Generic() when generic != null:
return generic(_that);case InstructionProgressDetail_Exposure() when exposure != null:
return exposure(_that);case InstructionProgressDetail_Filter() when filter != null:
return filter(_that);case InstructionProgressDetail_TargetWaiting() when targetWaiting != null:
return targetWaiting(_that);case InstructionProgressDetail_FlipHold() when flipHold != null:
return flipHold(_that);case InstructionProgressDetail_Center() when center != null:
return center(_that);case InstructionProgressDetail_Autofocus() when autofocus != null:
return autofocus(_that);case InstructionProgressDetail_Thermal() when thermal != null:
return thermal(_that);case InstructionProgressDetail_MeridianFlipRetry() when meridianFlipRetry != null:
return meridianFlipRetry(_that);case InstructionProgressDetail_SmartExposure() when smartExposure != null:
return smartExposure(_that);case InstructionProgressDetail_ExposureAdjusted() when exposureAdjusted != null:
return exposureAdjusted(_that);case InstructionProgressDetail_MeridianFlip() when meridianFlip != null:
return meridianFlip(_that);case InstructionProgressDetail_PolarAlignment() when polarAlignment != null:
return polarAlignment(_that);case InstructionProgressDetail_FrameAccepted() when frameAccepted != null:
return frameAccepted(_that);case InstructionProgressDetail_FrameRejected() when frameRejected != null:
return frameRejected(_that);case InstructionProgressDetail_Scheduler() when scheduler != null:
return scheduler(_that);case InstructionProgressDetail_IntegrationBudget() when integrationBudget != null:
return integrationBudget(_that);case InstructionProgressDetail_PluginNode() when pluginNode != null:
return pluginNode(_that);case InstructionProgressDetail_PhotometryFrame() when photometryFrame != null:
return photometryFrame(_that);case InstructionProgressDetail_PhotometryCadenceBroken() when photometryCadenceBroken != null:
return photometryCadenceBroken(_that);case InstructionProgressDetail_PhotometrySummary() when photometrySummary != null:
return photometrySummary(_that);case _:
  return null;

}
}
/// A variant of `when` that fallback to an `orElse` callback.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function()?  generic,TResult Function( int frame,  int total,  double durationSecs)?  exposure,TResult Function( String name,  int? position)?  filter,TResult Function( String target,  String condition,  double? altitudeDeg,  double? floorDeg)?  targetWaiting,TResult Function( double exposureSecs,  double firesInSecs,  double hourAngleHours,  double thresholdMin)?  flipHold,TResult Function( int attempt,  int maxAttempts,  double? lastSeparationArcsec,  double? solvedRaHours,  double? solvedDecDegrees)?  center,TResult Function( int step,  int totalSteps,  double? currentHfr,  int? starCount)?  autofocus,TResult Function( double? currentTempC,  double? targetTempC,  double? coolerPowerPercent)?  thermal,TResult Function( int failedAttempt,  int maxAttempts,  double retryInSecs)?  meridianFlipRetry,TResult Function( String currentFilter,  int planIndex,  int totalPlans,  int frameInPlan,  int totalFrames)?  smartExposure,TResult Function( double adaptedSecs,  double nominalSecs,  double? skyBrightnessMag,  String? filter,  String reason,  bool unchanged)?  exposureAdjusted,TResult Function( FlipReport report)?  meridianFlip,TResult Function( PolarAlignActivity? activity,  PlatformInt64 sinceUnixMs,  double? durationSecs,  int point,  int iteration)?  polarAlignment,TResult Function()?  frameAccepted,TResult Function()?  frameRejected,TResult Function()?  scheduler,TResult Function()?  integrationBudget,TResult Function()?  pluginNode,TResult Function()?  photometryFrame,TResult Function()?  photometryCadenceBroken,TResult Function()?  photometrySummary,required TResult orElse(),}) {final _that = this;
switch (_that) {
case InstructionProgressDetail_Generic() when generic != null:
return generic();case InstructionProgressDetail_Exposure() when exposure != null:
return exposure(_that.frame,_that.total,_that.durationSecs);case InstructionProgressDetail_Filter() when filter != null:
return filter(_that.name,_that.position);case InstructionProgressDetail_TargetWaiting() when targetWaiting != null:
return targetWaiting(_that.target,_that.condition,_that.altitudeDeg,_that.floorDeg);case InstructionProgressDetail_FlipHold() when flipHold != null:
return flipHold(_that.exposureSecs,_that.firesInSecs,_that.hourAngleHours,_that.thresholdMin);case InstructionProgressDetail_Center() when center != null:
return center(_that.attempt,_that.maxAttempts,_that.lastSeparationArcsec,_that.solvedRaHours,_that.solvedDecDegrees);case InstructionProgressDetail_Autofocus() when autofocus != null:
return autofocus(_that.step,_that.totalSteps,_that.currentHfr,_that.starCount);case InstructionProgressDetail_Thermal() when thermal != null:
return thermal(_that.currentTempC,_that.targetTempC,_that.coolerPowerPercent);case InstructionProgressDetail_MeridianFlipRetry() when meridianFlipRetry != null:
return meridianFlipRetry(_that.failedAttempt,_that.maxAttempts,_that.retryInSecs);case InstructionProgressDetail_SmartExposure() when smartExposure != null:
return smartExposure(_that.currentFilter,_that.planIndex,_that.totalPlans,_that.frameInPlan,_that.totalFrames);case InstructionProgressDetail_ExposureAdjusted() when exposureAdjusted != null:
return exposureAdjusted(_that.adaptedSecs,_that.nominalSecs,_that.skyBrightnessMag,_that.filter,_that.reason,_that.unchanged);case InstructionProgressDetail_MeridianFlip() when meridianFlip != null:
return meridianFlip(_that.report);case InstructionProgressDetail_PolarAlignment() when polarAlignment != null:
return polarAlignment(_that.activity,_that.sinceUnixMs,_that.durationSecs,_that.point,_that.iteration);case InstructionProgressDetail_FrameAccepted() when frameAccepted != null:
return frameAccepted();case InstructionProgressDetail_FrameRejected() when frameRejected != null:
return frameRejected();case InstructionProgressDetail_Scheduler() when scheduler != null:
return scheduler();case InstructionProgressDetail_IntegrationBudget() when integrationBudget != null:
return integrationBudget();case InstructionProgressDetail_PluginNode() when pluginNode != null:
return pluginNode();case InstructionProgressDetail_PhotometryFrame() when photometryFrame != null:
return photometryFrame();case InstructionProgressDetail_PhotometryCadenceBroken() when photometryCadenceBroken != null:
return photometryCadenceBroken();case InstructionProgressDetail_PhotometrySummary() when photometrySummary != null:
return photometrySummary();case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// As opposed to `map`, this offers destructuring.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case Subclass2(:final field2):
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function()  generic,required TResult Function( int frame,  int total,  double durationSecs)  exposure,required TResult Function( String name,  int? position)  filter,required TResult Function( String target,  String condition,  double? altitudeDeg,  double? floorDeg)  targetWaiting,required TResult Function( double exposureSecs,  double firesInSecs,  double hourAngleHours,  double thresholdMin)  flipHold,required TResult Function( int attempt,  int maxAttempts,  double? lastSeparationArcsec,  double? solvedRaHours,  double? solvedDecDegrees)  center,required TResult Function( int step,  int totalSteps,  double? currentHfr,  int? starCount)  autofocus,required TResult Function( double? currentTempC,  double? targetTempC,  double? coolerPowerPercent)  thermal,required TResult Function( int failedAttempt,  int maxAttempts,  double retryInSecs)  meridianFlipRetry,required TResult Function( String currentFilter,  int planIndex,  int totalPlans,  int frameInPlan,  int totalFrames)  smartExposure,required TResult Function( double adaptedSecs,  double nominalSecs,  double? skyBrightnessMag,  String? filter,  String reason,  bool unchanged)  exposureAdjusted,required TResult Function( FlipReport report)  meridianFlip,required TResult Function( PolarAlignActivity? activity,  PlatformInt64 sinceUnixMs,  double? durationSecs,  int point,  int iteration)  polarAlignment,required TResult Function()  frameAccepted,required TResult Function()  frameRejected,required TResult Function()  scheduler,required TResult Function()  integrationBudget,required TResult Function()  pluginNode,required TResult Function()  photometryFrame,required TResult Function()  photometryCadenceBroken,required TResult Function()  photometrySummary,}) {final _that = this;
switch (_that) {
case InstructionProgressDetail_Generic():
return generic();case InstructionProgressDetail_Exposure():
return exposure(_that.frame,_that.total,_that.durationSecs);case InstructionProgressDetail_Filter():
return filter(_that.name,_that.position);case InstructionProgressDetail_TargetWaiting():
return targetWaiting(_that.target,_that.condition,_that.altitudeDeg,_that.floorDeg);case InstructionProgressDetail_FlipHold():
return flipHold(_that.exposureSecs,_that.firesInSecs,_that.hourAngleHours,_that.thresholdMin);case InstructionProgressDetail_Center():
return center(_that.attempt,_that.maxAttempts,_that.lastSeparationArcsec,_that.solvedRaHours,_that.solvedDecDegrees);case InstructionProgressDetail_Autofocus():
return autofocus(_that.step,_that.totalSteps,_that.currentHfr,_that.starCount);case InstructionProgressDetail_Thermal():
return thermal(_that.currentTempC,_that.targetTempC,_that.coolerPowerPercent);case InstructionProgressDetail_MeridianFlipRetry():
return meridianFlipRetry(_that.failedAttempt,_that.maxAttempts,_that.retryInSecs);case InstructionProgressDetail_SmartExposure():
return smartExposure(_that.currentFilter,_that.planIndex,_that.totalPlans,_that.frameInPlan,_that.totalFrames);case InstructionProgressDetail_ExposureAdjusted():
return exposureAdjusted(_that.adaptedSecs,_that.nominalSecs,_that.skyBrightnessMag,_that.filter,_that.reason,_that.unchanged);case InstructionProgressDetail_MeridianFlip():
return meridianFlip(_that.report);case InstructionProgressDetail_PolarAlignment():
return polarAlignment(_that.activity,_that.sinceUnixMs,_that.durationSecs,_that.point,_that.iteration);case InstructionProgressDetail_FrameAccepted():
return frameAccepted();case InstructionProgressDetail_FrameRejected():
return frameRejected();case InstructionProgressDetail_Scheduler():
return scheduler();case InstructionProgressDetail_IntegrationBudget():
return integrationBudget();case InstructionProgressDetail_PluginNode():
return pluginNode();case InstructionProgressDetail_PhotometryFrame():
return photometryFrame();case InstructionProgressDetail_PhotometryCadenceBroken():
return photometryCadenceBroken();case InstructionProgressDetail_PhotometrySummary():
return photometrySummary();}
}
/// A variant of `when` that fallback to returning `null`
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function()?  generic,TResult? Function( int frame,  int total,  double durationSecs)?  exposure,TResult? Function( String name,  int? position)?  filter,TResult? Function( String target,  String condition,  double? altitudeDeg,  double? floorDeg)?  targetWaiting,TResult? Function( double exposureSecs,  double firesInSecs,  double hourAngleHours,  double thresholdMin)?  flipHold,TResult? Function( int attempt,  int maxAttempts,  double? lastSeparationArcsec,  double? solvedRaHours,  double? solvedDecDegrees)?  center,TResult? Function( int step,  int totalSteps,  double? currentHfr,  int? starCount)?  autofocus,TResult? Function( double? currentTempC,  double? targetTempC,  double? coolerPowerPercent)?  thermal,TResult? Function( int failedAttempt,  int maxAttempts,  double retryInSecs)?  meridianFlipRetry,TResult? Function( String currentFilter,  int planIndex,  int totalPlans,  int frameInPlan,  int totalFrames)?  smartExposure,TResult? Function( double adaptedSecs,  double nominalSecs,  double? skyBrightnessMag,  String? filter,  String reason,  bool unchanged)?  exposureAdjusted,TResult? Function( FlipReport report)?  meridianFlip,TResult? Function( PolarAlignActivity? activity,  PlatformInt64 sinceUnixMs,  double? durationSecs,  int point,  int iteration)?  polarAlignment,TResult? Function()?  frameAccepted,TResult? Function()?  frameRejected,TResult? Function()?  scheduler,TResult? Function()?  integrationBudget,TResult? Function()?  pluginNode,TResult? Function()?  photometryFrame,TResult? Function()?  photometryCadenceBroken,TResult? Function()?  photometrySummary,}) {final _that = this;
switch (_that) {
case InstructionProgressDetail_Generic() when generic != null:
return generic();case InstructionProgressDetail_Exposure() when exposure != null:
return exposure(_that.frame,_that.total,_that.durationSecs);case InstructionProgressDetail_Filter() when filter != null:
return filter(_that.name,_that.position);case InstructionProgressDetail_TargetWaiting() when targetWaiting != null:
return targetWaiting(_that.target,_that.condition,_that.altitudeDeg,_that.floorDeg);case InstructionProgressDetail_FlipHold() when flipHold != null:
return flipHold(_that.exposureSecs,_that.firesInSecs,_that.hourAngleHours,_that.thresholdMin);case InstructionProgressDetail_Center() when center != null:
return center(_that.attempt,_that.maxAttempts,_that.lastSeparationArcsec,_that.solvedRaHours,_that.solvedDecDegrees);case InstructionProgressDetail_Autofocus() when autofocus != null:
return autofocus(_that.step,_that.totalSteps,_that.currentHfr,_that.starCount);case InstructionProgressDetail_Thermal() when thermal != null:
return thermal(_that.currentTempC,_that.targetTempC,_that.coolerPowerPercent);case InstructionProgressDetail_MeridianFlipRetry() when meridianFlipRetry != null:
return meridianFlipRetry(_that.failedAttempt,_that.maxAttempts,_that.retryInSecs);case InstructionProgressDetail_SmartExposure() when smartExposure != null:
return smartExposure(_that.currentFilter,_that.planIndex,_that.totalPlans,_that.frameInPlan,_that.totalFrames);case InstructionProgressDetail_ExposureAdjusted() when exposureAdjusted != null:
return exposureAdjusted(_that.adaptedSecs,_that.nominalSecs,_that.skyBrightnessMag,_that.filter,_that.reason,_that.unchanged);case InstructionProgressDetail_MeridianFlip() when meridianFlip != null:
return meridianFlip(_that.report);case InstructionProgressDetail_PolarAlignment() when polarAlignment != null:
return polarAlignment(_that.activity,_that.sinceUnixMs,_that.durationSecs,_that.point,_that.iteration);case InstructionProgressDetail_FrameAccepted() when frameAccepted != null:
return frameAccepted();case InstructionProgressDetail_FrameRejected() when frameRejected != null:
return frameRejected();case InstructionProgressDetail_Scheduler() when scheduler != null:
return scheduler();case InstructionProgressDetail_IntegrationBudget() when integrationBudget != null:
return integrationBudget();case InstructionProgressDetail_PluginNode() when pluginNode != null:
return pluginNode();case InstructionProgressDetail_PhotometryFrame() when photometryFrame != null:
return photometryFrame();case InstructionProgressDetail_PhotometryCadenceBroken() when photometryCadenceBroken != null:
return photometryCadenceBroken();case InstructionProgressDetail_PhotometrySummary() when photometrySummary != null:
return photometrySummary();case _:
  return null;

}
}

}

/// @nodoc


class InstructionProgressDetail_Generic extends InstructionProgressDetail {
  const InstructionProgressDetail_Generic(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is InstructionProgressDetail_Generic);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'InstructionProgressDetail.generic()';
}


}




/// @nodoc


class InstructionProgressDetail_Exposure extends InstructionProgressDetail {
  const InstructionProgressDetail_Exposure({required this.frame, required this.total, required this.durationSecs}): super._();
  

 final  int frame;
 final  int total;
 final  double durationSecs;

/// Create a copy of InstructionProgressDetail
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$InstructionProgressDetail_ExposureCopyWith<InstructionProgressDetail_Exposure> get copyWith => _$InstructionProgressDetail_ExposureCopyWithImpl<InstructionProgressDetail_Exposure>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is InstructionProgressDetail_Exposure&&(identical(other.frame, frame) || other.frame == frame)&&(identical(other.total, total) || other.total == total)&&(identical(other.durationSecs, durationSecs) || other.durationSecs == durationSecs));
}


@override
int get hashCode => Object.hash(runtimeType,frame,total,durationSecs);

@override
String toString() {
  return 'InstructionProgressDetail.exposure(frame: $frame, total: $total, durationSecs: $durationSecs)';
}


}

/// @nodoc
abstract mixin class $InstructionProgressDetail_ExposureCopyWith<$Res> implements $InstructionProgressDetailCopyWith<$Res> {
  factory $InstructionProgressDetail_ExposureCopyWith(InstructionProgressDetail_Exposure value, $Res Function(InstructionProgressDetail_Exposure) _then) = _$InstructionProgressDetail_ExposureCopyWithImpl;
@useResult
$Res call({
 int frame, int total, double durationSecs
});




}
/// @nodoc
class _$InstructionProgressDetail_ExposureCopyWithImpl<$Res>
    implements $InstructionProgressDetail_ExposureCopyWith<$Res> {
  _$InstructionProgressDetail_ExposureCopyWithImpl(this._self, this._then);

  final InstructionProgressDetail_Exposure _self;
  final $Res Function(InstructionProgressDetail_Exposure) _then;

/// Create a copy of InstructionProgressDetail
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? frame = null,Object? total = null,Object? durationSecs = null,}) {
  return _then(InstructionProgressDetail_Exposure(
frame: null == frame ? _self.frame : frame // ignore: cast_nullable_to_non_nullable
as int,total: null == total ? _self.total : total // ignore: cast_nullable_to_non_nullable
as int,durationSecs: null == durationSecs ? _self.durationSecs : durationSecs // ignore: cast_nullable_to_non_nullable
as double,
  ));
}


}

/// @nodoc


class InstructionProgressDetail_Filter extends InstructionProgressDetail {
  const InstructionProgressDetail_Filter({required this.name, this.position}): super._();
  

 final  String name;
 final  int? position;

/// Create a copy of InstructionProgressDetail
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$InstructionProgressDetail_FilterCopyWith<InstructionProgressDetail_Filter> get copyWith => _$InstructionProgressDetail_FilterCopyWithImpl<InstructionProgressDetail_Filter>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is InstructionProgressDetail_Filter&&(identical(other.name, name) || other.name == name)&&(identical(other.position, position) || other.position == position));
}


@override
int get hashCode => Object.hash(runtimeType,name,position);

@override
String toString() {
  return 'InstructionProgressDetail.filter(name: $name, position: $position)';
}


}

/// @nodoc
abstract mixin class $InstructionProgressDetail_FilterCopyWith<$Res> implements $InstructionProgressDetailCopyWith<$Res> {
  factory $InstructionProgressDetail_FilterCopyWith(InstructionProgressDetail_Filter value, $Res Function(InstructionProgressDetail_Filter) _then) = _$InstructionProgressDetail_FilterCopyWithImpl;
@useResult
$Res call({
 String name, int? position
});




}
/// @nodoc
class _$InstructionProgressDetail_FilterCopyWithImpl<$Res>
    implements $InstructionProgressDetail_FilterCopyWith<$Res> {
  _$InstructionProgressDetail_FilterCopyWithImpl(this._self, this._then);

  final InstructionProgressDetail_Filter _self;
  final $Res Function(InstructionProgressDetail_Filter) _then;

/// Create a copy of InstructionProgressDetail
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? name = null,Object? position = freezed,}) {
  return _then(InstructionProgressDetail_Filter(
name: null == name ? _self.name : name // ignore: cast_nullable_to_non_nullable
as String,position: freezed == position ? _self.position : position // ignore: cast_nullable_to_non_nullable
as int?,
  ));
}


}

/// @nodoc


class InstructionProgressDetail_TargetWaiting extends InstructionProgressDetail {
  const InstructionProgressDetail_TargetWaiting({required this.target, required this.condition, this.altitudeDeg, this.floorDeg}): super._();
  

 final  String target;
 final  String condition;
 final  double? altitudeDeg;
 final  double? floorDeg;

/// Create a copy of InstructionProgressDetail
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$InstructionProgressDetail_TargetWaitingCopyWith<InstructionProgressDetail_TargetWaiting> get copyWith => _$InstructionProgressDetail_TargetWaitingCopyWithImpl<InstructionProgressDetail_TargetWaiting>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is InstructionProgressDetail_TargetWaiting&&(identical(other.target, target) || other.target == target)&&(identical(other.condition, condition) || other.condition == condition)&&(identical(other.altitudeDeg, altitudeDeg) || other.altitudeDeg == altitudeDeg)&&(identical(other.floorDeg, floorDeg) || other.floorDeg == floorDeg));
}


@override
int get hashCode => Object.hash(runtimeType,target,condition,altitudeDeg,floorDeg);

@override
String toString() {
  return 'InstructionProgressDetail.targetWaiting(target: $target, condition: $condition, altitudeDeg: $altitudeDeg, floorDeg: $floorDeg)';
}


}

/// @nodoc
abstract mixin class $InstructionProgressDetail_TargetWaitingCopyWith<$Res> implements $InstructionProgressDetailCopyWith<$Res> {
  factory $InstructionProgressDetail_TargetWaitingCopyWith(InstructionProgressDetail_TargetWaiting value, $Res Function(InstructionProgressDetail_TargetWaiting) _then) = _$InstructionProgressDetail_TargetWaitingCopyWithImpl;
@useResult
$Res call({
 String target, String condition, double? altitudeDeg, double? floorDeg
});




}
/// @nodoc
class _$InstructionProgressDetail_TargetWaitingCopyWithImpl<$Res>
    implements $InstructionProgressDetail_TargetWaitingCopyWith<$Res> {
  _$InstructionProgressDetail_TargetWaitingCopyWithImpl(this._self, this._then);

  final InstructionProgressDetail_TargetWaiting _self;
  final $Res Function(InstructionProgressDetail_TargetWaiting) _then;

/// Create a copy of InstructionProgressDetail
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? target = null,Object? condition = null,Object? altitudeDeg = freezed,Object? floorDeg = freezed,}) {
  return _then(InstructionProgressDetail_TargetWaiting(
target: null == target ? _self.target : target // ignore: cast_nullable_to_non_nullable
as String,condition: null == condition ? _self.condition : condition // ignore: cast_nullable_to_non_nullable
as String,altitudeDeg: freezed == altitudeDeg ? _self.altitudeDeg : altitudeDeg // ignore: cast_nullable_to_non_nullable
as double?,floorDeg: freezed == floorDeg ? _self.floorDeg : floorDeg // ignore: cast_nullable_to_non_nullable
as double?,
  ));
}


}

/// @nodoc


class InstructionProgressDetail_FlipHold extends InstructionProgressDetail {
  const InstructionProgressDetail_FlipHold({required this.exposureSecs, required this.firesInSecs, required this.hourAngleHours, required this.thresholdMin}): super._();
  

 final  double exposureSecs;
 final  double firesInSecs;
 final  double hourAngleHours;
 final  double thresholdMin;

/// Create a copy of InstructionProgressDetail
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$InstructionProgressDetail_FlipHoldCopyWith<InstructionProgressDetail_FlipHold> get copyWith => _$InstructionProgressDetail_FlipHoldCopyWithImpl<InstructionProgressDetail_FlipHold>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is InstructionProgressDetail_FlipHold&&(identical(other.exposureSecs, exposureSecs) || other.exposureSecs == exposureSecs)&&(identical(other.firesInSecs, firesInSecs) || other.firesInSecs == firesInSecs)&&(identical(other.hourAngleHours, hourAngleHours) || other.hourAngleHours == hourAngleHours)&&(identical(other.thresholdMin, thresholdMin) || other.thresholdMin == thresholdMin));
}


@override
int get hashCode => Object.hash(runtimeType,exposureSecs,firesInSecs,hourAngleHours,thresholdMin);

@override
String toString() {
  return 'InstructionProgressDetail.flipHold(exposureSecs: $exposureSecs, firesInSecs: $firesInSecs, hourAngleHours: $hourAngleHours, thresholdMin: $thresholdMin)';
}


}

/// @nodoc
abstract mixin class $InstructionProgressDetail_FlipHoldCopyWith<$Res> implements $InstructionProgressDetailCopyWith<$Res> {
  factory $InstructionProgressDetail_FlipHoldCopyWith(InstructionProgressDetail_FlipHold value, $Res Function(InstructionProgressDetail_FlipHold) _then) = _$InstructionProgressDetail_FlipHoldCopyWithImpl;
@useResult
$Res call({
 double exposureSecs, double firesInSecs, double hourAngleHours, double thresholdMin
});




}
/// @nodoc
class _$InstructionProgressDetail_FlipHoldCopyWithImpl<$Res>
    implements $InstructionProgressDetail_FlipHoldCopyWith<$Res> {
  _$InstructionProgressDetail_FlipHoldCopyWithImpl(this._self, this._then);

  final InstructionProgressDetail_FlipHold _self;
  final $Res Function(InstructionProgressDetail_FlipHold) _then;

/// Create a copy of InstructionProgressDetail
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? exposureSecs = null,Object? firesInSecs = null,Object? hourAngleHours = null,Object? thresholdMin = null,}) {
  return _then(InstructionProgressDetail_FlipHold(
exposureSecs: null == exposureSecs ? _self.exposureSecs : exposureSecs // ignore: cast_nullable_to_non_nullable
as double,firesInSecs: null == firesInSecs ? _self.firesInSecs : firesInSecs // ignore: cast_nullable_to_non_nullable
as double,hourAngleHours: null == hourAngleHours ? _self.hourAngleHours : hourAngleHours // ignore: cast_nullable_to_non_nullable
as double,thresholdMin: null == thresholdMin ? _self.thresholdMin : thresholdMin // ignore: cast_nullable_to_non_nullable
as double,
  ));
}


}

/// @nodoc


class InstructionProgressDetail_Center extends InstructionProgressDetail {
  const InstructionProgressDetail_Center({required this.attempt, required this.maxAttempts, this.lastSeparationArcsec, this.solvedRaHours, this.solvedDecDegrees}): super._();
  

 final  int attempt;
 final  int maxAttempts;
 final  double? lastSeparationArcsec;
 final  double? solvedRaHours;
 final  double? solvedDecDegrees;

/// Create a copy of InstructionProgressDetail
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$InstructionProgressDetail_CenterCopyWith<InstructionProgressDetail_Center> get copyWith => _$InstructionProgressDetail_CenterCopyWithImpl<InstructionProgressDetail_Center>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is InstructionProgressDetail_Center&&(identical(other.attempt, attempt) || other.attempt == attempt)&&(identical(other.maxAttempts, maxAttempts) || other.maxAttempts == maxAttempts)&&(identical(other.lastSeparationArcsec, lastSeparationArcsec) || other.lastSeparationArcsec == lastSeparationArcsec)&&(identical(other.solvedRaHours, solvedRaHours) || other.solvedRaHours == solvedRaHours)&&(identical(other.solvedDecDegrees, solvedDecDegrees) || other.solvedDecDegrees == solvedDecDegrees));
}


@override
int get hashCode => Object.hash(runtimeType,attempt,maxAttempts,lastSeparationArcsec,solvedRaHours,solvedDecDegrees);

@override
String toString() {
  return 'InstructionProgressDetail.center(attempt: $attempt, maxAttempts: $maxAttempts, lastSeparationArcsec: $lastSeparationArcsec, solvedRaHours: $solvedRaHours, solvedDecDegrees: $solvedDecDegrees)';
}


}

/// @nodoc
abstract mixin class $InstructionProgressDetail_CenterCopyWith<$Res> implements $InstructionProgressDetailCopyWith<$Res> {
  factory $InstructionProgressDetail_CenterCopyWith(InstructionProgressDetail_Center value, $Res Function(InstructionProgressDetail_Center) _then) = _$InstructionProgressDetail_CenterCopyWithImpl;
@useResult
$Res call({
 int attempt, int maxAttempts, double? lastSeparationArcsec, double? solvedRaHours, double? solvedDecDegrees
});




}
/// @nodoc
class _$InstructionProgressDetail_CenterCopyWithImpl<$Res>
    implements $InstructionProgressDetail_CenterCopyWith<$Res> {
  _$InstructionProgressDetail_CenterCopyWithImpl(this._self, this._then);

  final InstructionProgressDetail_Center _self;
  final $Res Function(InstructionProgressDetail_Center) _then;

/// Create a copy of InstructionProgressDetail
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? attempt = null,Object? maxAttempts = null,Object? lastSeparationArcsec = freezed,Object? solvedRaHours = freezed,Object? solvedDecDegrees = freezed,}) {
  return _then(InstructionProgressDetail_Center(
attempt: null == attempt ? _self.attempt : attempt // ignore: cast_nullable_to_non_nullable
as int,maxAttempts: null == maxAttempts ? _self.maxAttempts : maxAttempts // ignore: cast_nullable_to_non_nullable
as int,lastSeparationArcsec: freezed == lastSeparationArcsec ? _self.lastSeparationArcsec : lastSeparationArcsec // ignore: cast_nullable_to_non_nullable
as double?,solvedRaHours: freezed == solvedRaHours ? _self.solvedRaHours : solvedRaHours // ignore: cast_nullable_to_non_nullable
as double?,solvedDecDegrees: freezed == solvedDecDegrees ? _self.solvedDecDegrees : solvedDecDegrees // ignore: cast_nullable_to_non_nullable
as double?,
  ));
}


}

/// @nodoc


class InstructionProgressDetail_Autofocus extends InstructionProgressDetail {
  const InstructionProgressDetail_Autofocus({required this.step, required this.totalSteps, this.currentHfr, this.starCount}): super._();
  

 final  int step;
 final  int totalSteps;
 final  double? currentHfr;
 final  int? starCount;

/// Create a copy of InstructionProgressDetail
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$InstructionProgressDetail_AutofocusCopyWith<InstructionProgressDetail_Autofocus> get copyWith => _$InstructionProgressDetail_AutofocusCopyWithImpl<InstructionProgressDetail_Autofocus>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is InstructionProgressDetail_Autofocus&&(identical(other.step, step) || other.step == step)&&(identical(other.totalSteps, totalSteps) || other.totalSteps == totalSteps)&&(identical(other.currentHfr, currentHfr) || other.currentHfr == currentHfr)&&(identical(other.starCount, starCount) || other.starCount == starCount));
}


@override
int get hashCode => Object.hash(runtimeType,step,totalSteps,currentHfr,starCount);

@override
String toString() {
  return 'InstructionProgressDetail.autofocus(step: $step, totalSteps: $totalSteps, currentHfr: $currentHfr, starCount: $starCount)';
}


}

/// @nodoc
abstract mixin class $InstructionProgressDetail_AutofocusCopyWith<$Res> implements $InstructionProgressDetailCopyWith<$Res> {
  factory $InstructionProgressDetail_AutofocusCopyWith(InstructionProgressDetail_Autofocus value, $Res Function(InstructionProgressDetail_Autofocus) _then) = _$InstructionProgressDetail_AutofocusCopyWithImpl;
@useResult
$Res call({
 int step, int totalSteps, double? currentHfr, int? starCount
});




}
/// @nodoc
class _$InstructionProgressDetail_AutofocusCopyWithImpl<$Res>
    implements $InstructionProgressDetail_AutofocusCopyWith<$Res> {
  _$InstructionProgressDetail_AutofocusCopyWithImpl(this._self, this._then);

  final InstructionProgressDetail_Autofocus _self;
  final $Res Function(InstructionProgressDetail_Autofocus) _then;

/// Create a copy of InstructionProgressDetail
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? step = null,Object? totalSteps = null,Object? currentHfr = freezed,Object? starCount = freezed,}) {
  return _then(InstructionProgressDetail_Autofocus(
step: null == step ? _self.step : step // ignore: cast_nullable_to_non_nullable
as int,totalSteps: null == totalSteps ? _self.totalSteps : totalSteps // ignore: cast_nullable_to_non_nullable
as int,currentHfr: freezed == currentHfr ? _self.currentHfr : currentHfr // ignore: cast_nullable_to_non_nullable
as double?,starCount: freezed == starCount ? _self.starCount : starCount // ignore: cast_nullable_to_non_nullable
as int?,
  ));
}


}

/// @nodoc


class InstructionProgressDetail_Thermal extends InstructionProgressDetail {
  const InstructionProgressDetail_Thermal({this.currentTempC, this.targetTempC, this.coolerPowerPercent}): super._();
  

 final  double? currentTempC;
 final  double? targetTempC;
 final  double? coolerPowerPercent;

/// Create a copy of InstructionProgressDetail
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$InstructionProgressDetail_ThermalCopyWith<InstructionProgressDetail_Thermal> get copyWith => _$InstructionProgressDetail_ThermalCopyWithImpl<InstructionProgressDetail_Thermal>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is InstructionProgressDetail_Thermal&&(identical(other.currentTempC, currentTempC) || other.currentTempC == currentTempC)&&(identical(other.targetTempC, targetTempC) || other.targetTempC == targetTempC)&&(identical(other.coolerPowerPercent, coolerPowerPercent) || other.coolerPowerPercent == coolerPowerPercent));
}


@override
int get hashCode => Object.hash(runtimeType,currentTempC,targetTempC,coolerPowerPercent);

@override
String toString() {
  return 'InstructionProgressDetail.thermal(currentTempC: $currentTempC, targetTempC: $targetTempC, coolerPowerPercent: $coolerPowerPercent)';
}


}

/// @nodoc
abstract mixin class $InstructionProgressDetail_ThermalCopyWith<$Res> implements $InstructionProgressDetailCopyWith<$Res> {
  factory $InstructionProgressDetail_ThermalCopyWith(InstructionProgressDetail_Thermal value, $Res Function(InstructionProgressDetail_Thermal) _then) = _$InstructionProgressDetail_ThermalCopyWithImpl;
@useResult
$Res call({
 double? currentTempC, double? targetTempC, double? coolerPowerPercent
});




}
/// @nodoc
class _$InstructionProgressDetail_ThermalCopyWithImpl<$Res>
    implements $InstructionProgressDetail_ThermalCopyWith<$Res> {
  _$InstructionProgressDetail_ThermalCopyWithImpl(this._self, this._then);

  final InstructionProgressDetail_Thermal _self;
  final $Res Function(InstructionProgressDetail_Thermal) _then;

/// Create a copy of InstructionProgressDetail
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? currentTempC = freezed,Object? targetTempC = freezed,Object? coolerPowerPercent = freezed,}) {
  return _then(InstructionProgressDetail_Thermal(
currentTempC: freezed == currentTempC ? _self.currentTempC : currentTempC // ignore: cast_nullable_to_non_nullable
as double?,targetTempC: freezed == targetTempC ? _self.targetTempC : targetTempC // ignore: cast_nullable_to_non_nullable
as double?,coolerPowerPercent: freezed == coolerPowerPercent ? _self.coolerPowerPercent : coolerPowerPercent // ignore: cast_nullable_to_non_nullable
as double?,
  ));
}


}

/// @nodoc


class InstructionProgressDetail_MeridianFlipRetry extends InstructionProgressDetail {
  const InstructionProgressDetail_MeridianFlipRetry({required this.failedAttempt, required this.maxAttempts, required this.retryInSecs}): super._();
  

 final  int failedAttempt;
 final  int maxAttempts;
 final  double retryInSecs;

/// Create a copy of InstructionProgressDetail
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$InstructionProgressDetail_MeridianFlipRetryCopyWith<InstructionProgressDetail_MeridianFlipRetry> get copyWith => _$InstructionProgressDetail_MeridianFlipRetryCopyWithImpl<InstructionProgressDetail_MeridianFlipRetry>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is InstructionProgressDetail_MeridianFlipRetry&&(identical(other.failedAttempt, failedAttempt) || other.failedAttempt == failedAttempt)&&(identical(other.maxAttempts, maxAttempts) || other.maxAttempts == maxAttempts)&&(identical(other.retryInSecs, retryInSecs) || other.retryInSecs == retryInSecs));
}


@override
int get hashCode => Object.hash(runtimeType,failedAttempt,maxAttempts,retryInSecs);

@override
String toString() {
  return 'InstructionProgressDetail.meridianFlipRetry(failedAttempt: $failedAttempt, maxAttempts: $maxAttempts, retryInSecs: $retryInSecs)';
}


}

/// @nodoc
abstract mixin class $InstructionProgressDetail_MeridianFlipRetryCopyWith<$Res> implements $InstructionProgressDetailCopyWith<$Res> {
  factory $InstructionProgressDetail_MeridianFlipRetryCopyWith(InstructionProgressDetail_MeridianFlipRetry value, $Res Function(InstructionProgressDetail_MeridianFlipRetry) _then) = _$InstructionProgressDetail_MeridianFlipRetryCopyWithImpl;
@useResult
$Res call({
 int failedAttempt, int maxAttempts, double retryInSecs
});




}
/// @nodoc
class _$InstructionProgressDetail_MeridianFlipRetryCopyWithImpl<$Res>
    implements $InstructionProgressDetail_MeridianFlipRetryCopyWith<$Res> {
  _$InstructionProgressDetail_MeridianFlipRetryCopyWithImpl(this._self, this._then);

  final InstructionProgressDetail_MeridianFlipRetry _self;
  final $Res Function(InstructionProgressDetail_MeridianFlipRetry) _then;

/// Create a copy of InstructionProgressDetail
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? failedAttempt = null,Object? maxAttempts = null,Object? retryInSecs = null,}) {
  return _then(InstructionProgressDetail_MeridianFlipRetry(
failedAttempt: null == failedAttempt ? _self.failedAttempt : failedAttempt // ignore: cast_nullable_to_non_nullable
as int,maxAttempts: null == maxAttempts ? _self.maxAttempts : maxAttempts // ignore: cast_nullable_to_non_nullable
as int,retryInSecs: null == retryInSecs ? _self.retryInSecs : retryInSecs // ignore: cast_nullable_to_non_nullable
as double,
  ));
}


}

/// @nodoc


class InstructionProgressDetail_SmartExposure extends InstructionProgressDetail {
  const InstructionProgressDetail_SmartExposure({required this.currentFilter, required this.planIndex, required this.totalPlans, required this.frameInPlan, required this.totalFrames}): super._();
  

 final  String currentFilter;
 final  int planIndex;
 final  int totalPlans;
 final  int frameInPlan;
 final  int totalFrames;

/// Create a copy of InstructionProgressDetail
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$InstructionProgressDetail_SmartExposureCopyWith<InstructionProgressDetail_SmartExposure> get copyWith => _$InstructionProgressDetail_SmartExposureCopyWithImpl<InstructionProgressDetail_SmartExposure>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is InstructionProgressDetail_SmartExposure&&(identical(other.currentFilter, currentFilter) || other.currentFilter == currentFilter)&&(identical(other.planIndex, planIndex) || other.planIndex == planIndex)&&(identical(other.totalPlans, totalPlans) || other.totalPlans == totalPlans)&&(identical(other.frameInPlan, frameInPlan) || other.frameInPlan == frameInPlan)&&(identical(other.totalFrames, totalFrames) || other.totalFrames == totalFrames));
}


@override
int get hashCode => Object.hash(runtimeType,currentFilter,planIndex,totalPlans,frameInPlan,totalFrames);

@override
String toString() {
  return 'InstructionProgressDetail.smartExposure(currentFilter: $currentFilter, planIndex: $planIndex, totalPlans: $totalPlans, frameInPlan: $frameInPlan, totalFrames: $totalFrames)';
}


}

/// @nodoc
abstract mixin class $InstructionProgressDetail_SmartExposureCopyWith<$Res> implements $InstructionProgressDetailCopyWith<$Res> {
  factory $InstructionProgressDetail_SmartExposureCopyWith(InstructionProgressDetail_SmartExposure value, $Res Function(InstructionProgressDetail_SmartExposure) _then) = _$InstructionProgressDetail_SmartExposureCopyWithImpl;
@useResult
$Res call({
 String currentFilter, int planIndex, int totalPlans, int frameInPlan, int totalFrames
});




}
/// @nodoc
class _$InstructionProgressDetail_SmartExposureCopyWithImpl<$Res>
    implements $InstructionProgressDetail_SmartExposureCopyWith<$Res> {
  _$InstructionProgressDetail_SmartExposureCopyWithImpl(this._self, this._then);

  final InstructionProgressDetail_SmartExposure _self;
  final $Res Function(InstructionProgressDetail_SmartExposure) _then;

/// Create a copy of InstructionProgressDetail
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? currentFilter = null,Object? planIndex = null,Object? totalPlans = null,Object? frameInPlan = null,Object? totalFrames = null,}) {
  return _then(InstructionProgressDetail_SmartExposure(
currentFilter: null == currentFilter ? _self.currentFilter : currentFilter // ignore: cast_nullable_to_non_nullable
as String,planIndex: null == planIndex ? _self.planIndex : planIndex // ignore: cast_nullable_to_non_nullable
as int,totalPlans: null == totalPlans ? _self.totalPlans : totalPlans // ignore: cast_nullable_to_non_nullable
as int,frameInPlan: null == frameInPlan ? _self.frameInPlan : frameInPlan // ignore: cast_nullable_to_non_nullable
as int,totalFrames: null == totalFrames ? _self.totalFrames : totalFrames // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class InstructionProgressDetail_ExposureAdjusted extends InstructionProgressDetail {
  const InstructionProgressDetail_ExposureAdjusted({required this.adaptedSecs, required this.nominalSecs, this.skyBrightnessMag, this.filter, required this.reason, required this.unchanged}): super._();
  

 final  double adaptedSecs;
 final  double nominalSecs;
 final  double? skyBrightnessMag;
 final  String? filter;
/// The reason's wire word, as
/// `test_fixtures/wire_words/adaptive_exposure_reasons.json` lists them.
 final  String reason;
 final  bool unchanged;

/// Create a copy of InstructionProgressDetail
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$InstructionProgressDetail_ExposureAdjustedCopyWith<InstructionProgressDetail_ExposureAdjusted> get copyWith => _$InstructionProgressDetail_ExposureAdjustedCopyWithImpl<InstructionProgressDetail_ExposureAdjusted>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is InstructionProgressDetail_ExposureAdjusted&&(identical(other.adaptedSecs, adaptedSecs) || other.adaptedSecs == adaptedSecs)&&(identical(other.nominalSecs, nominalSecs) || other.nominalSecs == nominalSecs)&&(identical(other.skyBrightnessMag, skyBrightnessMag) || other.skyBrightnessMag == skyBrightnessMag)&&(identical(other.filter, filter) || other.filter == filter)&&(identical(other.reason, reason) || other.reason == reason)&&(identical(other.unchanged, unchanged) || other.unchanged == unchanged));
}


@override
int get hashCode => Object.hash(runtimeType,adaptedSecs,nominalSecs,skyBrightnessMag,filter,reason,unchanged);

@override
String toString() {
  return 'InstructionProgressDetail.exposureAdjusted(adaptedSecs: $adaptedSecs, nominalSecs: $nominalSecs, skyBrightnessMag: $skyBrightnessMag, filter: $filter, reason: $reason, unchanged: $unchanged)';
}


}

/// @nodoc
abstract mixin class $InstructionProgressDetail_ExposureAdjustedCopyWith<$Res> implements $InstructionProgressDetailCopyWith<$Res> {
  factory $InstructionProgressDetail_ExposureAdjustedCopyWith(InstructionProgressDetail_ExposureAdjusted value, $Res Function(InstructionProgressDetail_ExposureAdjusted) _then) = _$InstructionProgressDetail_ExposureAdjustedCopyWithImpl;
@useResult
$Res call({
 double adaptedSecs, double nominalSecs, double? skyBrightnessMag, String? filter, String reason, bool unchanged
});




}
/// @nodoc
class _$InstructionProgressDetail_ExposureAdjustedCopyWithImpl<$Res>
    implements $InstructionProgressDetail_ExposureAdjustedCopyWith<$Res> {
  _$InstructionProgressDetail_ExposureAdjustedCopyWithImpl(this._self, this._then);

  final InstructionProgressDetail_ExposureAdjusted _self;
  final $Res Function(InstructionProgressDetail_ExposureAdjusted) _then;

/// Create a copy of InstructionProgressDetail
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? adaptedSecs = null,Object? nominalSecs = null,Object? skyBrightnessMag = freezed,Object? filter = freezed,Object? reason = null,Object? unchanged = null,}) {
  return _then(InstructionProgressDetail_ExposureAdjusted(
adaptedSecs: null == adaptedSecs ? _self.adaptedSecs : adaptedSecs // ignore: cast_nullable_to_non_nullable
as double,nominalSecs: null == nominalSecs ? _self.nominalSecs : nominalSecs // ignore: cast_nullable_to_non_nullable
as double,skyBrightnessMag: freezed == skyBrightnessMag ? _self.skyBrightnessMag : skyBrightnessMag // ignore: cast_nullable_to_non_nullable
as double?,filter: freezed == filter ? _self.filter : filter // ignore: cast_nullable_to_non_nullable
as String?,reason: null == reason ? _self.reason : reason // ignore: cast_nullable_to_non_nullable
as String,unchanged: null == unchanged ? _self.unchanged : unchanged // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

/// @nodoc


class InstructionProgressDetail_MeridianFlip extends InstructionProgressDetail {
  const InstructionProgressDetail_MeridianFlip({required this.report}): super._();
  

 final  FlipReport report;

/// Create a copy of InstructionProgressDetail
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$InstructionProgressDetail_MeridianFlipCopyWith<InstructionProgressDetail_MeridianFlip> get copyWith => _$InstructionProgressDetail_MeridianFlipCopyWithImpl<InstructionProgressDetail_MeridianFlip>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is InstructionProgressDetail_MeridianFlip&&(identical(other.report, report) || other.report == report));
}


@override
int get hashCode => Object.hash(runtimeType,report);

@override
String toString() {
  return 'InstructionProgressDetail.meridianFlip(report: $report)';
}


}

/// @nodoc
abstract mixin class $InstructionProgressDetail_MeridianFlipCopyWith<$Res> implements $InstructionProgressDetailCopyWith<$Res> {
  factory $InstructionProgressDetail_MeridianFlipCopyWith(InstructionProgressDetail_MeridianFlip value, $Res Function(InstructionProgressDetail_MeridianFlip) _then) = _$InstructionProgressDetail_MeridianFlipCopyWithImpl;
@useResult
$Res call({
 FlipReport report
});


$FlipReportCopyWith<$Res> get report;

}
/// @nodoc
class _$InstructionProgressDetail_MeridianFlipCopyWithImpl<$Res>
    implements $InstructionProgressDetail_MeridianFlipCopyWith<$Res> {
  _$InstructionProgressDetail_MeridianFlipCopyWithImpl(this._self, this._then);

  final InstructionProgressDetail_MeridianFlip _self;
  final $Res Function(InstructionProgressDetail_MeridianFlip) _then;

/// Create a copy of InstructionProgressDetail
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? report = null,}) {
  return _then(InstructionProgressDetail_MeridianFlip(
report: null == report ? _self.report : report // ignore: cast_nullable_to_non_nullable
as FlipReport,
  ));
}

/// Create a copy of InstructionProgressDetail
/// with the given fields replaced by the non-null parameter values.
@override
@pragma('vm:prefer-inline')
$FlipReportCopyWith<$Res> get report {
  
  return $FlipReportCopyWith<$Res>(_self.report, (value) {
    return _then(_self.copyWith(report: value));
  });
}
}

/// @nodoc


class InstructionProgressDetail_PolarAlignment extends InstructionProgressDetail {
  const InstructionProgressDetail_PolarAlignment({this.activity, required this.sinceUnixMs, this.durationSecs, required this.point, required this.iteration}): super._();
  

 final  PolarAlignActivity? activity;
 final  PlatformInt64 sinceUnixMs;
 final  double? durationSecs;
/// The measurement point (1-3), 0 before the first and while
/// adjusting.
 final  int point;
/// The adjustment frame, from 1; 0 while measuring.
 final  int iteration;

/// Create a copy of InstructionProgressDetail
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$InstructionProgressDetail_PolarAlignmentCopyWith<InstructionProgressDetail_PolarAlignment> get copyWith => _$InstructionProgressDetail_PolarAlignmentCopyWithImpl<InstructionProgressDetail_PolarAlignment>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is InstructionProgressDetail_PolarAlignment&&(identical(other.activity, activity) || other.activity == activity)&&(identical(other.sinceUnixMs, sinceUnixMs) || other.sinceUnixMs == sinceUnixMs)&&(identical(other.durationSecs, durationSecs) || other.durationSecs == durationSecs)&&(identical(other.point, point) || other.point == point)&&(identical(other.iteration, iteration) || other.iteration == iteration));
}


@override
int get hashCode => Object.hash(runtimeType,activity,sinceUnixMs,durationSecs,point,iteration);

@override
String toString() {
  return 'InstructionProgressDetail.polarAlignment(activity: $activity, sinceUnixMs: $sinceUnixMs, durationSecs: $durationSecs, point: $point, iteration: $iteration)';
}


}

/// @nodoc
abstract mixin class $InstructionProgressDetail_PolarAlignmentCopyWith<$Res> implements $InstructionProgressDetailCopyWith<$Res> {
  factory $InstructionProgressDetail_PolarAlignmentCopyWith(InstructionProgressDetail_PolarAlignment value, $Res Function(InstructionProgressDetail_PolarAlignment) _then) = _$InstructionProgressDetail_PolarAlignmentCopyWithImpl;
@useResult
$Res call({
 PolarAlignActivity? activity, PlatformInt64 sinceUnixMs, double? durationSecs, int point, int iteration
});




}
/// @nodoc
class _$InstructionProgressDetail_PolarAlignmentCopyWithImpl<$Res>
    implements $InstructionProgressDetail_PolarAlignmentCopyWith<$Res> {
  _$InstructionProgressDetail_PolarAlignmentCopyWithImpl(this._self, this._then);

  final InstructionProgressDetail_PolarAlignment _self;
  final $Res Function(InstructionProgressDetail_PolarAlignment) _then;

/// Create a copy of InstructionProgressDetail
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? activity = freezed,Object? sinceUnixMs = null,Object? durationSecs = freezed,Object? point = null,Object? iteration = null,}) {
  return _then(InstructionProgressDetail_PolarAlignment(
activity: freezed == activity ? _self.activity : activity // ignore: cast_nullable_to_non_nullable
as PolarAlignActivity?,sinceUnixMs: null == sinceUnixMs ? _self.sinceUnixMs : sinceUnixMs // ignore: cast_nullable_to_non_nullable
as PlatformInt64,durationSecs: freezed == durationSecs ? _self.durationSecs : durationSecs // ignore: cast_nullable_to_non_nullable
as double?,point: null == point ? _self.point : point // ignore: cast_nullable_to_non_nullable
as int,iteration: null == iteration ? _self.iteration : iteration // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class InstructionProgressDetail_FrameAccepted extends InstructionProgressDetail {
  const InstructionProgressDetail_FrameAccepted(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is InstructionProgressDetail_FrameAccepted);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'InstructionProgressDetail.frameAccepted()';
}


}




/// @nodoc


class InstructionProgressDetail_FrameRejected extends InstructionProgressDetail {
  const InstructionProgressDetail_FrameRejected(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is InstructionProgressDetail_FrameRejected);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'InstructionProgressDetail.frameRejected()';
}


}




/// @nodoc


class InstructionProgressDetail_Scheduler extends InstructionProgressDetail {
  const InstructionProgressDetail_Scheduler(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is InstructionProgressDetail_Scheduler);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'InstructionProgressDetail.scheduler()';
}


}




/// @nodoc


class InstructionProgressDetail_IntegrationBudget extends InstructionProgressDetail {
  const InstructionProgressDetail_IntegrationBudget(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is InstructionProgressDetail_IntegrationBudget);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'InstructionProgressDetail.integrationBudget()';
}


}




/// @nodoc


class InstructionProgressDetail_PluginNode extends InstructionProgressDetail {
  const InstructionProgressDetail_PluginNode(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is InstructionProgressDetail_PluginNode);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'InstructionProgressDetail.pluginNode()';
}


}




/// @nodoc


class InstructionProgressDetail_PhotometryFrame extends InstructionProgressDetail {
  const InstructionProgressDetail_PhotometryFrame(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is InstructionProgressDetail_PhotometryFrame);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'InstructionProgressDetail.photometryFrame()';
}


}




/// @nodoc


class InstructionProgressDetail_PhotometryCadenceBroken extends InstructionProgressDetail {
  const InstructionProgressDetail_PhotometryCadenceBroken(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is InstructionProgressDetail_PhotometryCadenceBroken);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'InstructionProgressDetail.photometryCadenceBroken()';
}


}




/// @nodoc


class InstructionProgressDetail_PhotometrySummary extends InstructionProgressDetail {
  const InstructionProgressDetail_PhotometrySummary(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is InstructionProgressDetail_PhotometrySummary);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'InstructionProgressDetail.photometrySummary()';
}


}




/// @nodoc
mixin _$RecoveryStage {





@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is RecoveryStage);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'RecoveryStage()';
}


}

/// @nodoc
class $RecoveryStageCopyWith<$Res>  {
$RecoveryStageCopyWith(RecoveryStage _, $Res Function(RecoveryStage) __);
}


/// Adds pattern-matching-related methods to [RecoveryStage].
extension RecoveryStagePatterns on RecoveryStage {
/// A variant of `map` that fallback to returning `orElse`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( RecoveryStage_Started value)?  started,TResult Function( RecoveryStage_Progress value)?  progress,TResult Function( RecoveryStage_Completed value)?  completed,TResult Function( RecoveryStage_GaveUp value)?  gaveUp,required TResult orElse(),}){
final _that = this;
switch (_that) {
case RecoveryStage_Started() when started != null:
return started(_that);case RecoveryStage_Progress() when progress != null:
return progress(_that);case RecoveryStage_Completed() when completed != null:
return completed(_that);case RecoveryStage_GaveUp() when gaveUp != null:
return gaveUp(_that);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// Callbacks receives the raw object, upcasted.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case final Subclass2 value:
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( RecoveryStage_Started value)  started,required TResult Function( RecoveryStage_Progress value)  progress,required TResult Function( RecoveryStage_Completed value)  completed,required TResult Function( RecoveryStage_GaveUp value)  gaveUp,}){
final _that = this;
switch (_that) {
case RecoveryStage_Started():
return started(_that);case RecoveryStage_Progress():
return progress(_that);case RecoveryStage_Completed():
return completed(_that);case RecoveryStage_GaveUp():
return gaveUp(_that);}
}
/// A variant of `map` that fallback to returning `null`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( RecoveryStage_Started value)?  started,TResult? Function( RecoveryStage_Progress value)?  progress,TResult? Function( RecoveryStage_Completed value)?  completed,TResult? Function( RecoveryStage_GaveUp value)?  gaveUp,}){
final _that = this;
switch (_that) {
case RecoveryStage_Started() when started != null:
return started(_that);case RecoveryStage_Progress() when progress != null:
return progress(_that);case RecoveryStage_Completed() when completed != null:
return completed(_that);case RecoveryStage_GaveUp() when gaveUp != null:
return gaveUp(_that);case _:
  return null;

}
}
/// A variant of `when` that fallback to an `orElse` callback.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function()?  started,TResult Function()?  progress,TResult Function()?  completed,TResult Function( bool abortedByUser)?  gaveUp,required TResult orElse(),}) {final _that = this;
switch (_that) {
case RecoveryStage_Started() when started != null:
return started();case RecoveryStage_Progress() when progress != null:
return progress();case RecoveryStage_Completed() when completed != null:
return completed();case RecoveryStage_GaveUp() when gaveUp != null:
return gaveUp(_that.abortedByUser);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// As opposed to `map`, this offers destructuring.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case Subclass2(:final field2):
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function()  started,required TResult Function()  progress,required TResult Function()  completed,required TResult Function( bool abortedByUser)  gaveUp,}) {final _that = this;
switch (_that) {
case RecoveryStage_Started():
return started();case RecoveryStage_Progress():
return progress();case RecoveryStage_Completed():
return completed();case RecoveryStage_GaveUp():
return gaveUp(_that.abortedByUser);}
}
/// A variant of `when` that fallback to returning `null`
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function()?  started,TResult? Function()?  progress,TResult? Function()?  completed,TResult? Function( bool abortedByUser)?  gaveUp,}) {final _that = this;
switch (_that) {
case RecoveryStage_Started() when started != null:
return started();case RecoveryStage_Progress() when progress != null:
return progress();case RecoveryStage_Completed() when completed != null:
return completed();case RecoveryStage_GaveUp() when gaveUp != null:
return gaveUp(_that.abortedByUser);case _:
  return null;

}
}

}

/// @nodoc


class RecoveryStage_Started extends RecoveryStage {
  const RecoveryStage_Started(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is RecoveryStage_Started);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'RecoveryStage.started()';
}


}




/// @nodoc


class RecoveryStage_Progress extends RecoveryStage {
  const RecoveryStage_Progress(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is RecoveryStage_Progress);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'RecoveryStage.progress()';
}


}




/// @nodoc


class RecoveryStage_Completed extends RecoveryStage {
  const RecoveryStage_Completed(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is RecoveryStage_Completed);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'RecoveryStage.completed()';
}


}




/// @nodoc


class RecoveryStage_GaveUp extends RecoveryStage {
  const RecoveryStage_GaveUp({required this.abortedByUser}): super._();
  

 final  bool abortedByUser;

/// Create a copy of RecoveryStage
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$RecoveryStage_GaveUpCopyWith<RecoveryStage_GaveUp> get copyWith => _$RecoveryStage_GaveUpCopyWithImpl<RecoveryStage_GaveUp>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is RecoveryStage_GaveUp&&(identical(other.abortedByUser, abortedByUser) || other.abortedByUser == abortedByUser));
}


@override
int get hashCode => Object.hash(runtimeType,abortedByUser);

@override
String toString() {
  return 'RecoveryStage.gaveUp(abortedByUser: $abortedByUser)';
}


}

/// @nodoc
abstract mixin class $RecoveryStage_GaveUpCopyWith<$Res> implements $RecoveryStageCopyWith<$Res> {
  factory $RecoveryStage_GaveUpCopyWith(RecoveryStage_GaveUp value, $Res Function(RecoveryStage_GaveUp) _then) = _$RecoveryStage_GaveUpCopyWithImpl;
@useResult
$Res call({
 bool abortedByUser
});




}
/// @nodoc
class _$RecoveryStage_GaveUpCopyWithImpl<$Res>
    implements $RecoveryStage_GaveUpCopyWith<$Res> {
  _$RecoveryStage_GaveUpCopyWithImpl(this._self, this._then);

  final RecoveryStage_GaveUp _self;
  final $Res Function(RecoveryStage_GaveUp) _then;

/// Create a copy of RecoveryStage
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? abortedByUser = null,}) {
  return _then(RecoveryStage_GaveUp(
abortedByUser: null == abortedByUser ? _self.abortedByUser : abortedByUser // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

/// @nodoc
mixin _$SequencerEvent {





@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SequencerEvent);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'SequencerEvent()';
}


}

/// @nodoc
class $SequencerEventCopyWith<$Res>  {
$SequencerEventCopyWith(SequencerEvent _, $Res Function(SequencerEvent) __);
}


/// Adds pattern-matching-related methods to [SequencerEvent].
extension SequencerEventPatterns on SequencerEvent {
/// A variant of `map` that fallback to returning `orElse`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( SequencerEvent_Started value)?  started,TResult Function( SequencerEvent_Paused value)?  paused,TResult Function( SequencerEvent_Resumed value)?  resumed,TResult Function( SequencerEvent_RunEnding value)?  runEnding,TResult Function( SequencerEvent_ActionHold value)?  actionHold,TResult Function( SequencerEvent_Stopped value)?  stopped,TResult Function( SequencerEvent_Completed value)?  completed,TResult Function( SequencerEvent_Failed value)?  failed,TResult Function( SequencerEvent_NodeStarted value)?  nodeStarted,TResult Function( SequencerEvent_NodeCompleted value)?  nodeCompleted,TResult Function( SequencerEvent_Progress value)?  progress,TResult Function( SequencerEvent_TargetChanged value)?  targetChanged,TResult Function( SequencerEvent_TargetCompleted value)?  targetCompleted,TResult Function( SequencerEvent_ExposureStarted value)?  exposureStarted,TResult Function( SequencerEvent_ExposureCompleted value)?  exposureCompleted,TResult Function( SequencerEvent_Error value)?  error,TResult Function( SequencerEvent_MeridianFlipOutcome value)?  meridianFlipOutcome,TResult Function( SequencerEvent_TriggerFired value)?  triggerFired,TResult Function( SequencerEvent_InstructionProgress value)?  instructionProgress,TResult Function( SequencerEvent_DitherPerformed value)?  ditherPerformed,TResult Function( SequencerEvent_FrameWatchReport value)?  frameWatchReport,TResult Function( SequencerEvent_DepthGoalCompleted value)?  depthGoalCompleted,TResult Function( SequencerEvent_FrameAccepted value)?  frameAccepted,TResult Function( SequencerEvent_FrameRejected value)?  frameRejected,TResult Function( SequencerEvent_SchedulerDecision value)?  schedulerDecision,TResult Function( SequencerEvent_IntegrationBudget value)?  integrationBudget,TResult Function( SequencerEvent_ExposureAdjusted value)?  exposureAdjusted,TResult Function( SequencerEvent_PhotometryFrame value)?  photometryFrame,TResult Function( SequencerEvent_PhotometryCadenceBroken value)?  photometryCadenceBroken,TResult Function( SequencerEvent_PhotometrySummary value)?  photometrySummary,TResult Function( SequencerEvent_Recovery value)?  recovery,TResult Function( SequencerEvent_PluginNodeRequested value)?  pluginNodeRequested,TResult Function( SequencerEvent_PluginNodeProgress value)?  pluginNodeProgress,TResult Function( SequencerEvent_DecisionLogged value)?  decisionLogged,required TResult orElse(),}){
final _that = this;
switch (_that) {
case SequencerEvent_Started() when started != null:
return started(_that);case SequencerEvent_Paused() when paused != null:
return paused(_that);case SequencerEvent_Resumed() when resumed != null:
return resumed(_that);case SequencerEvent_RunEnding() when runEnding != null:
return runEnding(_that);case SequencerEvent_ActionHold() when actionHold != null:
return actionHold(_that);case SequencerEvent_Stopped() when stopped != null:
return stopped(_that);case SequencerEvent_Completed() when completed != null:
return completed(_that);case SequencerEvent_Failed() when failed != null:
return failed(_that);case SequencerEvent_NodeStarted() when nodeStarted != null:
return nodeStarted(_that);case SequencerEvent_NodeCompleted() when nodeCompleted != null:
return nodeCompleted(_that);case SequencerEvent_Progress() when progress != null:
return progress(_that);case SequencerEvent_TargetChanged() when targetChanged != null:
return targetChanged(_that);case SequencerEvent_TargetCompleted() when targetCompleted != null:
return targetCompleted(_that);case SequencerEvent_ExposureStarted() when exposureStarted != null:
return exposureStarted(_that);case SequencerEvent_ExposureCompleted() when exposureCompleted != null:
return exposureCompleted(_that);case SequencerEvent_Error() when error != null:
return error(_that);case SequencerEvent_MeridianFlipOutcome() when meridianFlipOutcome != null:
return meridianFlipOutcome(_that);case SequencerEvent_TriggerFired() when triggerFired != null:
return triggerFired(_that);case SequencerEvent_InstructionProgress() when instructionProgress != null:
return instructionProgress(_that);case SequencerEvent_DitherPerformed() when ditherPerformed != null:
return ditherPerformed(_that);case SequencerEvent_FrameWatchReport() when frameWatchReport != null:
return frameWatchReport(_that);case SequencerEvent_DepthGoalCompleted() when depthGoalCompleted != null:
return depthGoalCompleted(_that);case SequencerEvent_FrameAccepted() when frameAccepted != null:
return frameAccepted(_that);case SequencerEvent_FrameRejected() when frameRejected != null:
return frameRejected(_that);case SequencerEvent_SchedulerDecision() when schedulerDecision != null:
return schedulerDecision(_that);case SequencerEvent_IntegrationBudget() when integrationBudget != null:
return integrationBudget(_that);case SequencerEvent_ExposureAdjusted() when exposureAdjusted != null:
return exposureAdjusted(_that);case SequencerEvent_PhotometryFrame() when photometryFrame != null:
return photometryFrame(_that);case SequencerEvent_PhotometryCadenceBroken() when photometryCadenceBroken != null:
return photometryCadenceBroken(_that);case SequencerEvent_PhotometrySummary() when photometrySummary != null:
return photometrySummary(_that);case SequencerEvent_Recovery() when recovery != null:
return recovery(_that);case SequencerEvent_PluginNodeRequested() when pluginNodeRequested != null:
return pluginNodeRequested(_that);case SequencerEvent_PluginNodeProgress() when pluginNodeProgress != null:
return pluginNodeProgress(_that);case SequencerEvent_DecisionLogged() when decisionLogged != null:
return decisionLogged(_that);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// Callbacks receives the raw object, upcasted.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case final Subclass2 value:
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( SequencerEvent_Started value)  started,required TResult Function( SequencerEvent_Paused value)  paused,required TResult Function( SequencerEvent_Resumed value)  resumed,required TResult Function( SequencerEvent_RunEnding value)  runEnding,required TResult Function( SequencerEvent_ActionHold value)  actionHold,required TResult Function( SequencerEvent_Stopped value)  stopped,required TResult Function( SequencerEvent_Completed value)  completed,required TResult Function( SequencerEvent_Failed value)  failed,required TResult Function( SequencerEvent_NodeStarted value)  nodeStarted,required TResult Function( SequencerEvent_NodeCompleted value)  nodeCompleted,required TResult Function( SequencerEvent_Progress value)  progress,required TResult Function( SequencerEvent_TargetChanged value)  targetChanged,required TResult Function( SequencerEvent_TargetCompleted value)  targetCompleted,required TResult Function( SequencerEvent_ExposureStarted value)  exposureStarted,required TResult Function( SequencerEvent_ExposureCompleted value)  exposureCompleted,required TResult Function( SequencerEvent_Error value)  error,required TResult Function( SequencerEvent_MeridianFlipOutcome value)  meridianFlipOutcome,required TResult Function( SequencerEvent_TriggerFired value)  triggerFired,required TResult Function( SequencerEvent_InstructionProgress value)  instructionProgress,required TResult Function( SequencerEvent_DitherPerformed value)  ditherPerformed,required TResult Function( SequencerEvent_FrameWatchReport value)  frameWatchReport,required TResult Function( SequencerEvent_DepthGoalCompleted value)  depthGoalCompleted,required TResult Function( SequencerEvent_FrameAccepted value)  frameAccepted,required TResult Function( SequencerEvent_FrameRejected value)  frameRejected,required TResult Function( SequencerEvent_SchedulerDecision value)  schedulerDecision,required TResult Function( SequencerEvent_IntegrationBudget value)  integrationBudget,required TResult Function( SequencerEvent_ExposureAdjusted value)  exposureAdjusted,required TResult Function( SequencerEvent_PhotometryFrame value)  photometryFrame,required TResult Function( SequencerEvent_PhotometryCadenceBroken value)  photometryCadenceBroken,required TResult Function( SequencerEvent_PhotometrySummary value)  photometrySummary,required TResult Function( SequencerEvent_Recovery value)  recovery,required TResult Function( SequencerEvent_PluginNodeRequested value)  pluginNodeRequested,required TResult Function( SequencerEvent_PluginNodeProgress value)  pluginNodeProgress,required TResult Function( SequencerEvent_DecisionLogged value)  decisionLogged,}){
final _that = this;
switch (_that) {
case SequencerEvent_Started():
return started(_that);case SequencerEvent_Paused():
return paused(_that);case SequencerEvent_Resumed():
return resumed(_that);case SequencerEvent_RunEnding():
return runEnding(_that);case SequencerEvent_ActionHold():
return actionHold(_that);case SequencerEvent_Stopped():
return stopped(_that);case SequencerEvent_Completed():
return completed(_that);case SequencerEvent_Failed():
return failed(_that);case SequencerEvent_NodeStarted():
return nodeStarted(_that);case SequencerEvent_NodeCompleted():
return nodeCompleted(_that);case SequencerEvent_Progress():
return progress(_that);case SequencerEvent_TargetChanged():
return targetChanged(_that);case SequencerEvent_TargetCompleted():
return targetCompleted(_that);case SequencerEvent_ExposureStarted():
return exposureStarted(_that);case SequencerEvent_ExposureCompleted():
return exposureCompleted(_that);case SequencerEvent_Error():
return error(_that);case SequencerEvent_MeridianFlipOutcome():
return meridianFlipOutcome(_that);case SequencerEvent_TriggerFired():
return triggerFired(_that);case SequencerEvent_InstructionProgress():
return instructionProgress(_that);case SequencerEvent_DitherPerformed():
return ditherPerformed(_that);case SequencerEvent_FrameWatchReport():
return frameWatchReport(_that);case SequencerEvent_DepthGoalCompleted():
return depthGoalCompleted(_that);case SequencerEvent_FrameAccepted():
return frameAccepted(_that);case SequencerEvent_FrameRejected():
return frameRejected(_that);case SequencerEvent_SchedulerDecision():
return schedulerDecision(_that);case SequencerEvent_IntegrationBudget():
return integrationBudget(_that);case SequencerEvent_ExposureAdjusted():
return exposureAdjusted(_that);case SequencerEvent_PhotometryFrame():
return photometryFrame(_that);case SequencerEvent_PhotometryCadenceBroken():
return photometryCadenceBroken(_that);case SequencerEvent_PhotometrySummary():
return photometrySummary(_that);case SequencerEvent_Recovery():
return recovery(_that);case SequencerEvent_PluginNodeRequested():
return pluginNodeRequested(_that);case SequencerEvent_PluginNodeProgress():
return pluginNodeProgress(_that);case SequencerEvent_DecisionLogged():
return decisionLogged(_that);}
}
/// A variant of `map` that fallback to returning `null`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( SequencerEvent_Started value)?  started,TResult? Function( SequencerEvent_Paused value)?  paused,TResult? Function( SequencerEvent_Resumed value)?  resumed,TResult? Function( SequencerEvent_RunEnding value)?  runEnding,TResult? Function( SequencerEvent_ActionHold value)?  actionHold,TResult? Function( SequencerEvent_Stopped value)?  stopped,TResult? Function( SequencerEvent_Completed value)?  completed,TResult? Function( SequencerEvent_Failed value)?  failed,TResult? Function( SequencerEvent_NodeStarted value)?  nodeStarted,TResult? Function( SequencerEvent_NodeCompleted value)?  nodeCompleted,TResult? Function( SequencerEvent_Progress value)?  progress,TResult? Function( SequencerEvent_TargetChanged value)?  targetChanged,TResult? Function( SequencerEvent_TargetCompleted value)?  targetCompleted,TResult? Function( SequencerEvent_ExposureStarted value)?  exposureStarted,TResult? Function( SequencerEvent_ExposureCompleted value)?  exposureCompleted,TResult? Function( SequencerEvent_Error value)?  error,TResult? Function( SequencerEvent_MeridianFlipOutcome value)?  meridianFlipOutcome,TResult? Function( SequencerEvent_TriggerFired value)?  triggerFired,TResult? Function( SequencerEvent_InstructionProgress value)?  instructionProgress,TResult? Function( SequencerEvent_DitherPerformed value)?  ditherPerformed,TResult? Function( SequencerEvent_FrameWatchReport value)?  frameWatchReport,TResult? Function( SequencerEvent_DepthGoalCompleted value)?  depthGoalCompleted,TResult? Function( SequencerEvent_FrameAccepted value)?  frameAccepted,TResult? Function( SequencerEvent_FrameRejected value)?  frameRejected,TResult? Function( SequencerEvent_SchedulerDecision value)?  schedulerDecision,TResult? Function( SequencerEvent_IntegrationBudget value)?  integrationBudget,TResult? Function( SequencerEvent_ExposureAdjusted value)?  exposureAdjusted,TResult? Function( SequencerEvent_PhotometryFrame value)?  photometryFrame,TResult? Function( SequencerEvent_PhotometryCadenceBroken value)?  photometryCadenceBroken,TResult? Function( SequencerEvent_PhotometrySummary value)?  photometrySummary,TResult? Function( SequencerEvent_Recovery value)?  recovery,TResult? Function( SequencerEvent_PluginNodeRequested value)?  pluginNodeRequested,TResult? Function( SequencerEvent_PluginNodeProgress value)?  pluginNodeProgress,TResult? Function( SequencerEvent_DecisionLogged value)?  decisionLogged,}){
final _that = this;
switch (_that) {
case SequencerEvent_Started() when started != null:
return started(_that);case SequencerEvent_Paused() when paused != null:
return paused(_that);case SequencerEvent_Resumed() when resumed != null:
return resumed(_that);case SequencerEvent_RunEnding() when runEnding != null:
return runEnding(_that);case SequencerEvent_ActionHold() when actionHold != null:
return actionHold(_that);case SequencerEvent_Stopped() when stopped != null:
return stopped(_that);case SequencerEvent_Completed() when completed != null:
return completed(_that);case SequencerEvent_Failed() when failed != null:
return failed(_that);case SequencerEvent_NodeStarted() when nodeStarted != null:
return nodeStarted(_that);case SequencerEvent_NodeCompleted() when nodeCompleted != null:
return nodeCompleted(_that);case SequencerEvent_Progress() when progress != null:
return progress(_that);case SequencerEvent_TargetChanged() when targetChanged != null:
return targetChanged(_that);case SequencerEvent_TargetCompleted() when targetCompleted != null:
return targetCompleted(_that);case SequencerEvent_ExposureStarted() when exposureStarted != null:
return exposureStarted(_that);case SequencerEvent_ExposureCompleted() when exposureCompleted != null:
return exposureCompleted(_that);case SequencerEvent_Error() when error != null:
return error(_that);case SequencerEvent_MeridianFlipOutcome() when meridianFlipOutcome != null:
return meridianFlipOutcome(_that);case SequencerEvent_TriggerFired() when triggerFired != null:
return triggerFired(_that);case SequencerEvent_InstructionProgress() when instructionProgress != null:
return instructionProgress(_that);case SequencerEvent_DitherPerformed() when ditherPerformed != null:
return ditherPerformed(_that);case SequencerEvent_FrameWatchReport() when frameWatchReport != null:
return frameWatchReport(_that);case SequencerEvent_DepthGoalCompleted() when depthGoalCompleted != null:
return depthGoalCompleted(_that);case SequencerEvent_FrameAccepted() when frameAccepted != null:
return frameAccepted(_that);case SequencerEvent_FrameRejected() when frameRejected != null:
return frameRejected(_that);case SequencerEvent_SchedulerDecision() when schedulerDecision != null:
return schedulerDecision(_that);case SequencerEvent_IntegrationBudget() when integrationBudget != null:
return integrationBudget(_that);case SequencerEvent_ExposureAdjusted() when exposureAdjusted != null:
return exposureAdjusted(_that);case SequencerEvent_PhotometryFrame() when photometryFrame != null:
return photometryFrame(_that);case SequencerEvent_PhotometryCadenceBroken() when photometryCadenceBroken != null:
return photometryCadenceBroken(_that);case SequencerEvent_PhotometrySummary() when photometrySummary != null:
return photometrySummary(_that);case SequencerEvent_Recovery() when recovery != null:
return recovery(_that);case SequencerEvent_PluginNodeRequested() when pluginNodeRequested != null:
return pluginNodeRequested(_that);case SequencerEvent_PluginNodeProgress() when pluginNodeProgress != null:
return pluginNodeProgress(_that);case SequencerEvent_DecisionLogged() when decisionLogged != null:
return decisionLogged(_that);case _:
  return null;

}
}
/// A variant of `when` that fallback to an `orElse` callback.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function( String sequenceName,  bool calibrationOnly)?  started,TResult Function( SequencerPauseCause? pauseCause,  String? pauseDetail)?  paused,TResult Function()?  resumed,TResult Function( String note)?  runEnding,TResult Function( bool held)?  actionHold,TResult Function( PlatformInt64? sequenceRunId)?  stopped,TResult Function()?  completed,TResult Function( String error)?  failed,TResult Function( String nodeId,  String nodeName,  String? nodeType,  String? frameType)?  nodeStarted,TResult Function( String nodeId,  String status)?  nodeCompleted,TResult Function( int current,  int total)?  progress,TResult Function( String targetName,  double? ra,  double? dec)?  targetChanged,TResult Function( String targetName)?  targetCompleted,TResult Function( int frame,  int total,  String? filter,  double durationSecs)?  exposureStarted,TResult Function( int frame,  int total,  double durationSecs)?  exposureCompleted,TResult Function( String message,  SequencerErrorKind kind,  SequencerNotice? notice)?  error,TResult Function( FlipOutcome outcome,  String targetName,  String newPierSide,  double durationSecs,  int attempts,  List<String> failedSteps,  String? error,  String? actionTaken)?  meridianFlipOutcome,TResult Function( String triggerId,  String triggerName,  SequencerTriggerAction action,  SequencerNightEnd? nightEnd)?  triggerFired,TResult Function( String nodeId,  String instruction,  double progressPercent,  String detail,  InstructionProgressDetail report)?  instructionProgress,TResult Function( String? nodeId)?  ditherPerformed,TResult Function( String kind,  String payloadJson)?  frameWatchReport,TResult Function( String nodeId,  String filterName,  String goalId,  BigInt revision,  int evidenceFrames,  int confirmationFrames,  double score,  double threshold)?  depthGoalCompleted,TResult Function( String nodeId,  int frame,  int total,  double? hfr,  double? eccentricity,  int? starCount,  int acceptedTotal,  int rejectedTotal,  String? savePath,  FrameCaptureMetadata capture)?  frameAccepted,TResult Function( String nodeId,  int frame,  int total,  String reason,  double? hfr,  double? eccentricity,  int? starCount,  String rejectPath,  int consecutiveRejects,  int acceptedTotal,  int rejectedTotal,  String? likelyCauseLabel,  List<String> evidence,  double? skyBrightnessAtCapture,  double? cloudCoverAtCapture,  double? windAtCapture,  double? guideRmsAtCapture,  double? sensorTempAtCapture,  FrameCaptureMetadata capture)?  frameRejected,TResult Function( String nodeId,  int decisionCounter,  String? pickedTargetId,  String? pickedTargetName,  double? pickedScore,  List<SchedulerScoreEntry> scores)?  schedulerDecision,TResult Function( String targetId,  String filter,  double completedSecs,  double budgetSecs,  double fraction,  bool budgetMet)?  integrationBudget,TResult Function( String nodeId,  double adaptedSecs,  double nominalSecs,  double? skyBrightnessMag,  String? filter,  String reason,  bool unchanged)?  exposureAdjusted,TResult Function( String nodeId,  String targetDesignation,  List<String> referenceStars,  int frame,  int total,  String filter,  double exposureSecs,  double? airmass,  double? fwhmArcsec,  double? snr,  double mjdObs,  double frameStartUnix,  bool accepted,  String? rejectReason,  bool reduceLive,  bool applyDifferential)?  photometryFrame,TResult Function( String nodeId,  int frame,  int total,  double gapSecs,  double maxGapSecs,  int cadenceBreaks)?  photometryCadenceBroken,TResult Function( String nodeId,  String targetDesignation,  String filter,  int framesCaptured,  int cadenceBreaks,  String? lastRejectReason)?  photometrySummary,TResult Function( RecoveryStage stage,  RecoverySnapshot snapshot)?  recovery,TResult Function( String nodeId,  String requestId,  String pluginId,  String nodeTypeId,  String configJson,  String? displayName,  int timeoutSecs)?  pluginNodeRequested,TResult Function( String nodeId,  String pluginId,  String nodeTypeId,  String detailJson)?  pluginNodeProgress,TResult Function( String timestampIso,  String category,  String summary,  String detailsJson,  String? nodeId,  PlatformInt64? sequenceRunId,  SequencerNotice? notice,  SequencerStop? stop)?  decisionLogged,required TResult orElse(),}) {final _that = this;
switch (_that) {
case SequencerEvent_Started() when started != null:
return started(_that.sequenceName,_that.calibrationOnly);case SequencerEvent_Paused() when paused != null:
return paused(_that.pauseCause,_that.pauseDetail);case SequencerEvent_Resumed() when resumed != null:
return resumed();case SequencerEvent_RunEnding() when runEnding != null:
return runEnding(_that.note);case SequencerEvent_ActionHold() when actionHold != null:
return actionHold(_that.held);case SequencerEvent_Stopped() when stopped != null:
return stopped(_that.sequenceRunId);case SequencerEvent_Completed() when completed != null:
return completed();case SequencerEvent_Failed() when failed != null:
return failed(_that.error);case SequencerEvent_NodeStarted() when nodeStarted != null:
return nodeStarted(_that.nodeId,_that.nodeName,_that.nodeType,_that.frameType);case SequencerEvent_NodeCompleted() when nodeCompleted != null:
return nodeCompleted(_that.nodeId,_that.status);case SequencerEvent_Progress() when progress != null:
return progress(_that.current,_that.total);case SequencerEvent_TargetChanged() when targetChanged != null:
return targetChanged(_that.targetName,_that.ra,_that.dec);case SequencerEvent_TargetCompleted() when targetCompleted != null:
return targetCompleted(_that.targetName);case SequencerEvent_ExposureStarted() when exposureStarted != null:
return exposureStarted(_that.frame,_that.total,_that.filter,_that.durationSecs);case SequencerEvent_ExposureCompleted() when exposureCompleted != null:
return exposureCompleted(_that.frame,_that.total,_that.durationSecs);case SequencerEvent_Error() when error != null:
return error(_that.message,_that.kind,_that.notice);case SequencerEvent_MeridianFlipOutcome() when meridianFlipOutcome != null:
return meridianFlipOutcome(_that.outcome,_that.targetName,_that.newPierSide,_that.durationSecs,_that.attempts,_that.failedSteps,_that.error,_that.actionTaken);case SequencerEvent_TriggerFired() when triggerFired != null:
return triggerFired(_that.triggerId,_that.triggerName,_that.action,_that.nightEnd);case SequencerEvent_InstructionProgress() when instructionProgress != null:
return instructionProgress(_that.nodeId,_that.instruction,_that.progressPercent,_that.detail,_that.report);case SequencerEvent_DitherPerformed() when ditherPerformed != null:
return ditherPerformed(_that.nodeId);case SequencerEvent_FrameWatchReport() when frameWatchReport != null:
return frameWatchReport(_that.kind,_that.payloadJson);case SequencerEvent_DepthGoalCompleted() when depthGoalCompleted != null:
return depthGoalCompleted(_that.nodeId,_that.filterName,_that.goalId,_that.revision,_that.evidenceFrames,_that.confirmationFrames,_that.score,_that.threshold);case SequencerEvent_FrameAccepted() when frameAccepted != null:
return frameAccepted(_that.nodeId,_that.frame,_that.total,_that.hfr,_that.eccentricity,_that.starCount,_that.acceptedTotal,_that.rejectedTotal,_that.savePath,_that.capture);case SequencerEvent_FrameRejected() when frameRejected != null:
return frameRejected(_that.nodeId,_that.frame,_that.total,_that.reason,_that.hfr,_that.eccentricity,_that.starCount,_that.rejectPath,_that.consecutiveRejects,_that.acceptedTotal,_that.rejectedTotal,_that.likelyCauseLabel,_that.evidence,_that.skyBrightnessAtCapture,_that.cloudCoverAtCapture,_that.windAtCapture,_that.guideRmsAtCapture,_that.sensorTempAtCapture,_that.capture);case SequencerEvent_SchedulerDecision() when schedulerDecision != null:
return schedulerDecision(_that.nodeId,_that.decisionCounter,_that.pickedTargetId,_that.pickedTargetName,_that.pickedScore,_that.scores);case SequencerEvent_IntegrationBudget() when integrationBudget != null:
return integrationBudget(_that.targetId,_that.filter,_that.completedSecs,_that.budgetSecs,_that.fraction,_that.budgetMet);case SequencerEvent_ExposureAdjusted() when exposureAdjusted != null:
return exposureAdjusted(_that.nodeId,_that.adaptedSecs,_that.nominalSecs,_that.skyBrightnessMag,_that.filter,_that.reason,_that.unchanged);case SequencerEvent_PhotometryFrame() when photometryFrame != null:
return photometryFrame(_that.nodeId,_that.targetDesignation,_that.referenceStars,_that.frame,_that.total,_that.filter,_that.exposureSecs,_that.airmass,_that.fwhmArcsec,_that.snr,_that.mjdObs,_that.frameStartUnix,_that.accepted,_that.rejectReason,_that.reduceLive,_that.applyDifferential);case SequencerEvent_PhotometryCadenceBroken() when photometryCadenceBroken != null:
return photometryCadenceBroken(_that.nodeId,_that.frame,_that.total,_that.gapSecs,_that.maxGapSecs,_that.cadenceBreaks);case SequencerEvent_PhotometrySummary() when photometrySummary != null:
return photometrySummary(_that.nodeId,_that.targetDesignation,_that.filter,_that.framesCaptured,_that.cadenceBreaks,_that.lastRejectReason);case SequencerEvent_Recovery() when recovery != null:
return recovery(_that.stage,_that.snapshot);case SequencerEvent_PluginNodeRequested() when pluginNodeRequested != null:
return pluginNodeRequested(_that.nodeId,_that.requestId,_that.pluginId,_that.nodeTypeId,_that.configJson,_that.displayName,_that.timeoutSecs);case SequencerEvent_PluginNodeProgress() when pluginNodeProgress != null:
return pluginNodeProgress(_that.nodeId,_that.pluginId,_that.nodeTypeId,_that.detailJson);case SequencerEvent_DecisionLogged() when decisionLogged != null:
return decisionLogged(_that.timestampIso,_that.category,_that.summary,_that.detailsJson,_that.nodeId,_that.sequenceRunId,_that.notice,_that.stop);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// As opposed to `map`, this offers destructuring.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case Subclass2(:final field2):
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function( String sequenceName,  bool calibrationOnly)  started,required TResult Function( SequencerPauseCause? pauseCause,  String? pauseDetail)  paused,required TResult Function()  resumed,required TResult Function( String note)  runEnding,required TResult Function( bool held)  actionHold,required TResult Function( PlatformInt64? sequenceRunId)  stopped,required TResult Function()  completed,required TResult Function( String error)  failed,required TResult Function( String nodeId,  String nodeName,  String? nodeType,  String? frameType)  nodeStarted,required TResult Function( String nodeId,  String status)  nodeCompleted,required TResult Function( int current,  int total)  progress,required TResult Function( String targetName,  double? ra,  double? dec)  targetChanged,required TResult Function( String targetName)  targetCompleted,required TResult Function( int frame,  int total,  String? filter,  double durationSecs)  exposureStarted,required TResult Function( int frame,  int total,  double durationSecs)  exposureCompleted,required TResult Function( String message,  SequencerErrorKind kind,  SequencerNotice? notice)  error,required TResult Function( FlipOutcome outcome,  String targetName,  String newPierSide,  double durationSecs,  int attempts,  List<String> failedSteps,  String? error,  String? actionTaken)  meridianFlipOutcome,required TResult Function( String triggerId,  String triggerName,  SequencerTriggerAction action,  SequencerNightEnd? nightEnd)  triggerFired,required TResult Function( String nodeId,  String instruction,  double progressPercent,  String detail,  InstructionProgressDetail report)  instructionProgress,required TResult Function( String? nodeId)  ditherPerformed,required TResult Function( String kind,  String payloadJson)  frameWatchReport,required TResult Function( String nodeId,  String filterName,  String goalId,  BigInt revision,  int evidenceFrames,  int confirmationFrames,  double score,  double threshold)  depthGoalCompleted,required TResult Function( String nodeId,  int frame,  int total,  double? hfr,  double? eccentricity,  int? starCount,  int acceptedTotal,  int rejectedTotal,  String? savePath,  FrameCaptureMetadata capture)  frameAccepted,required TResult Function( String nodeId,  int frame,  int total,  String reason,  double? hfr,  double? eccentricity,  int? starCount,  String rejectPath,  int consecutiveRejects,  int acceptedTotal,  int rejectedTotal,  String? likelyCauseLabel,  List<String> evidence,  double? skyBrightnessAtCapture,  double? cloudCoverAtCapture,  double? windAtCapture,  double? guideRmsAtCapture,  double? sensorTempAtCapture,  FrameCaptureMetadata capture)  frameRejected,required TResult Function( String nodeId,  int decisionCounter,  String? pickedTargetId,  String? pickedTargetName,  double? pickedScore,  List<SchedulerScoreEntry> scores)  schedulerDecision,required TResult Function( String targetId,  String filter,  double completedSecs,  double budgetSecs,  double fraction,  bool budgetMet)  integrationBudget,required TResult Function( String nodeId,  double adaptedSecs,  double nominalSecs,  double? skyBrightnessMag,  String? filter,  String reason,  bool unchanged)  exposureAdjusted,required TResult Function( String nodeId,  String targetDesignation,  List<String> referenceStars,  int frame,  int total,  String filter,  double exposureSecs,  double? airmass,  double? fwhmArcsec,  double? snr,  double mjdObs,  double frameStartUnix,  bool accepted,  String? rejectReason,  bool reduceLive,  bool applyDifferential)  photometryFrame,required TResult Function( String nodeId,  int frame,  int total,  double gapSecs,  double maxGapSecs,  int cadenceBreaks)  photometryCadenceBroken,required TResult Function( String nodeId,  String targetDesignation,  String filter,  int framesCaptured,  int cadenceBreaks,  String? lastRejectReason)  photometrySummary,required TResult Function( RecoveryStage stage,  RecoverySnapshot snapshot)  recovery,required TResult Function( String nodeId,  String requestId,  String pluginId,  String nodeTypeId,  String configJson,  String? displayName,  int timeoutSecs)  pluginNodeRequested,required TResult Function( String nodeId,  String pluginId,  String nodeTypeId,  String detailJson)  pluginNodeProgress,required TResult Function( String timestampIso,  String category,  String summary,  String detailsJson,  String? nodeId,  PlatformInt64? sequenceRunId,  SequencerNotice? notice,  SequencerStop? stop)  decisionLogged,}) {final _that = this;
switch (_that) {
case SequencerEvent_Started():
return started(_that.sequenceName,_that.calibrationOnly);case SequencerEvent_Paused():
return paused(_that.pauseCause,_that.pauseDetail);case SequencerEvent_Resumed():
return resumed();case SequencerEvent_RunEnding():
return runEnding(_that.note);case SequencerEvent_ActionHold():
return actionHold(_that.held);case SequencerEvent_Stopped():
return stopped(_that.sequenceRunId);case SequencerEvent_Completed():
return completed();case SequencerEvent_Failed():
return failed(_that.error);case SequencerEvent_NodeStarted():
return nodeStarted(_that.nodeId,_that.nodeName,_that.nodeType,_that.frameType);case SequencerEvent_NodeCompleted():
return nodeCompleted(_that.nodeId,_that.status);case SequencerEvent_Progress():
return progress(_that.current,_that.total);case SequencerEvent_TargetChanged():
return targetChanged(_that.targetName,_that.ra,_that.dec);case SequencerEvent_TargetCompleted():
return targetCompleted(_that.targetName);case SequencerEvent_ExposureStarted():
return exposureStarted(_that.frame,_that.total,_that.filter,_that.durationSecs);case SequencerEvent_ExposureCompleted():
return exposureCompleted(_that.frame,_that.total,_that.durationSecs);case SequencerEvent_Error():
return error(_that.message,_that.kind,_that.notice);case SequencerEvent_MeridianFlipOutcome():
return meridianFlipOutcome(_that.outcome,_that.targetName,_that.newPierSide,_that.durationSecs,_that.attempts,_that.failedSteps,_that.error,_that.actionTaken);case SequencerEvent_TriggerFired():
return triggerFired(_that.triggerId,_that.triggerName,_that.action,_that.nightEnd);case SequencerEvent_InstructionProgress():
return instructionProgress(_that.nodeId,_that.instruction,_that.progressPercent,_that.detail,_that.report);case SequencerEvent_DitherPerformed():
return ditherPerformed(_that.nodeId);case SequencerEvent_FrameWatchReport():
return frameWatchReport(_that.kind,_that.payloadJson);case SequencerEvent_DepthGoalCompleted():
return depthGoalCompleted(_that.nodeId,_that.filterName,_that.goalId,_that.revision,_that.evidenceFrames,_that.confirmationFrames,_that.score,_that.threshold);case SequencerEvent_FrameAccepted():
return frameAccepted(_that.nodeId,_that.frame,_that.total,_that.hfr,_that.eccentricity,_that.starCount,_that.acceptedTotal,_that.rejectedTotal,_that.savePath,_that.capture);case SequencerEvent_FrameRejected():
return frameRejected(_that.nodeId,_that.frame,_that.total,_that.reason,_that.hfr,_that.eccentricity,_that.starCount,_that.rejectPath,_that.consecutiveRejects,_that.acceptedTotal,_that.rejectedTotal,_that.likelyCauseLabel,_that.evidence,_that.skyBrightnessAtCapture,_that.cloudCoverAtCapture,_that.windAtCapture,_that.guideRmsAtCapture,_that.sensorTempAtCapture,_that.capture);case SequencerEvent_SchedulerDecision():
return schedulerDecision(_that.nodeId,_that.decisionCounter,_that.pickedTargetId,_that.pickedTargetName,_that.pickedScore,_that.scores);case SequencerEvent_IntegrationBudget():
return integrationBudget(_that.targetId,_that.filter,_that.completedSecs,_that.budgetSecs,_that.fraction,_that.budgetMet);case SequencerEvent_ExposureAdjusted():
return exposureAdjusted(_that.nodeId,_that.adaptedSecs,_that.nominalSecs,_that.skyBrightnessMag,_that.filter,_that.reason,_that.unchanged);case SequencerEvent_PhotometryFrame():
return photometryFrame(_that.nodeId,_that.targetDesignation,_that.referenceStars,_that.frame,_that.total,_that.filter,_that.exposureSecs,_that.airmass,_that.fwhmArcsec,_that.snr,_that.mjdObs,_that.frameStartUnix,_that.accepted,_that.rejectReason,_that.reduceLive,_that.applyDifferential);case SequencerEvent_PhotometryCadenceBroken():
return photometryCadenceBroken(_that.nodeId,_that.frame,_that.total,_that.gapSecs,_that.maxGapSecs,_that.cadenceBreaks);case SequencerEvent_PhotometrySummary():
return photometrySummary(_that.nodeId,_that.targetDesignation,_that.filter,_that.framesCaptured,_that.cadenceBreaks,_that.lastRejectReason);case SequencerEvent_Recovery():
return recovery(_that.stage,_that.snapshot);case SequencerEvent_PluginNodeRequested():
return pluginNodeRequested(_that.nodeId,_that.requestId,_that.pluginId,_that.nodeTypeId,_that.configJson,_that.displayName,_that.timeoutSecs);case SequencerEvent_PluginNodeProgress():
return pluginNodeProgress(_that.nodeId,_that.pluginId,_that.nodeTypeId,_that.detailJson);case SequencerEvent_DecisionLogged():
return decisionLogged(_that.timestampIso,_that.category,_that.summary,_that.detailsJson,_that.nodeId,_that.sequenceRunId,_that.notice,_that.stop);}
}
/// A variant of `when` that fallback to returning `null`
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function( String sequenceName,  bool calibrationOnly)?  started,TResult? Function( SequencerPauseCause? pauseCause,  String? pauseDetail)?  paused,TResult? Function()?  resumed,TResult? Function( String note)?  runEnding,TResult? Function( bool held)?  actionHold,TResult? Function( PlatformInt64? sequenceRunId)?  stopped,TResult? Function()?  completed,TResult? Function( String error)?  failed,TResult? Function( String nodeId,  String nodeName,  String? nodeType,  String? frameType)?  nodeStarted,TResult? Function( String nodeId,  String status)?  nodeCompleted,TResult? Function( int current,  int total)?  progress,TResult? Function( String targetName,  double? ra,  double? dec)?  targetChanged,TResult? Function( String targetName)?  targetCompleted,TResult? Function( int frame,  int total,  String? filter,  double durationSecs)?  exposureStarted,TResult? Function( int frame,  int total,  double durationSecs)?  exposureCompleted,TResult? Function( String message,  SequencerErrorKind kind,  SequencerNotice? notice)?  error,TResult? Function( FlipOutcome outcome,  String targetName,  String newPierSide,  double durationSecs,  int attempts,  List<String> failedSteps,  String? error,  String? actionTaken)?  meridianFlipOutcome,TResult? Function( String triggerId,  String triggerName,  SequencerTriggerAction action,  SequencerNightEnd? nightEnd)?  triggerFired,TResult? Function( String nodeId,  String instruction,  double progressPercent,  String detail,  InstructionProgressDetail report)?  instructionProgress,TResult? Function( String? nodeId)?  ditherPerformed,TResult? Function( String kind,  String payloadJson)?  frameWatchReport,TResult? Function( String nodeId,  String filterName,  String goalId,  BigInt revision,  int evidenceFrames,  int confirmationFrames,  double score,  double threshold)?  depthGoalCompleted,TResult? Function( String nodeId,  int frame,  int total,  double? hfr,  double? eccentricity,  int? starCount,  int acceptedTotal,  int rejectedTotal,  String? savePath,  FrameCaptureMetadata capture)?  frameAccepted,TResult? Function( String nodeId,  int frame,  int total,  String reason,  double? hfr,  double? eccentricity,  int? starCount,  String rejectPath,  int consecutiveRejects,  int acceptedTotal,  int rejectedTotal,  String? likelyCauseLabel,  List<String> evidence,  double? skyBrightnessAtCapture,  double? cloudCoverAtCapture,  double? windAtCapture,  double? guideRmsAtCapture,  double? sensorTempAtCapture,  FrameCaptureMetadata capture)?  frameRejected,TResult? Function( String nodeId,  int decisionCounter,  String? pickedTargetId,  String? pickedTargetName,  double? pickedScore,  List<SchedulerScoreEntry> scores)?  schedulerDecision,TResult? Function( String targetId,  String filter,  double completedSecs,  double budgetSecs,  double fraction,  bool budgetMet)?  integrationBudget,TResult? Function( String nodeId,  double adaptedSecs,  double nominalSecs,  double? skyBrightnessMag,  String? filter,  String reason,  bool unchanged)?  exposureAdjusted,TResult? Function( String nodeId,  String targetDesignation,  List<String> referenceStars,  int frame,  int total,  String filter,  double exposureSecs,  double? airmass,  double? fwhmArcsec,  double? snr,  double mjdObs,  double frameStartUnix,  bool accepted,  String? rejectReason,  bool reduceLive,  bool applyDifferential)?  photometryFrame,TResult? Function( String nodeId,  int frame,  int total,  double gapSecs,  double maxGapSecs,  int cadenceBreaks)?  photometryCadenceBroken,TResult? Function( String nodeId,  String targetDesignation,  String filter,  int framesCaptured,  int cadenceBreaks,  String? lastRejectReason)?  photometrySummary,TResult? Function( RecoveryStage stage,  RecoverySnapshot snapshot)?  recovery,TResult? Function( String nodeId,  String requestId,  String pluginId,  String nodeTypeId,  String configJson,  String? displayName,  int timeoutSecs)?  pluginNodeRequested,TResult? Function( String nodeId,  String pluginId,  String nodeTypeId,  String detailJson)?  pluginNodeProgress,TResult? Function( String timestampIso,  String category,  String summary,  String detailsJson,  String? nodeId,  PlatformInt64? sequenceRunId,  SequencerNotice? notice,  SequencerStop? stop)?  decisionLogged,}) {final _that = this;
switch (_that) {
case SequencerEvent_Started() when started != null:
return started(_that.sequenceName,_that.calibrationOnly);case SequencerEvent_Paused() when paused != null:
return paused(_that.pauseCause,_that.pauseDetail);case SequencerEvent_Resumed() when resumed != null:
return resumed();case SequencerEvent_RunEnding() when runEnding != null:
return runEnding(_that.note);case SequencerEvent_ActionHold() when actionHold != null:
return actionHold(_that.held);case SequencerEvent_Stopped() when stopped != null:
return stopped(_that.sequenceRunId);case SequencerEvent_Completed() when completed != null:
return completed();case SequencerEvent_Failed() when failed != null:
return failed(_that.error);case SequencerEvent_NodeStarted() when nodeStarted != null:
return nodeStarted(_that.nodeId,_that.nodeName,_that.nodeType,_that.frameType);case SequencerEvent_NodeCompleted() when nodeCompleted != null:
return nodeCompleted(_that.nodeId,_that.status);case SequencerEvent_Progress() when progress != null:
return progress(_that.current,_that.total);case SequencerEvent_TargetChanged() when targetChanged != null:
return targetChanged(_that.targetName,_that.ra,_that.dec);case SequencerEvent_TargetCompleted() when targetCompleted != null:
return targetCompleted(_that.targetName);case SequencerEvent_ExposureStarted() when exposureStarted != null:
return exposureStarted(_that.frame,_that.total,_that.filter,_that.durationSecs);case SequencerEvent_ExposureCompleted() when exposureCompleted != null:
return exposureCompleted(_that.frame,_that.total,_that.durationSecs);case SequencerEvent_Error() when error != null:
return error(_that.message,_that.kind,_that.notice);case SequencerEvent_MeridianFlipOutcome() when meridianFlipOutcome != null:
return meridianFlipOutcome(_that.outcome,_that.targetName,_that.newPierSide,_that.durationSecs,_that.attempts,_that.failedSteps,_that.error,_that.actionTaken);case SequencerEvent_TriggerFired() when triggerFired != null:
return triggerFired(_that.triggerId,_that.triggerName,_that.action,_that.nightEnd);case SequencerEvent_InstructionProgress() when instructionProgress != null:
return instructionProgress(_that.nodeId,_that.instruction,_that.progressPercent,_that.detail,_that.report);case SequencerEvent_DitherPerformed() when ditherPerformed != null:
return ditherPerformed(_that.nodeId);case SequencerEvent_FrameWatchReport() when frameWatchReport != null:
return frameWatchReport(_that.kind,_that.payloadJson);case SequencerEvent_DepthGoalCompleted() when depthGoalCompleted != null:
return depthGoalCompleted(_that.nodeId,_that.filterName,_that.goalId,_that.revision,_that.evidenceFrames,_that.confirmationFrames,_that.score,_that.threshold);case SequencerEvent_FrameAccepted() when frameAccepted != null:
return frameAccepted(_that.nodeId,_that.frame,_that.total,_that.hfr,_that.eccentricity,_that.starCount,_that.acceptedTotal,_that.rejectedTotal,_that.savePath,_that.capture);case SequencerEvent_FrameRejected() when frameRejected != null:
return frameRejected(_that.nodeId,_that.frame,_that.total,_that.reason,_that.hfr,_that.eccentricity,_that.starCount,_that.rejectPath,_that.consecutiveRejects,_that.acceptedTotal,_that.rejectedTotal,_that.likelyCauseLabel,_that.evidence,_that.skyBrightnessAtCapture,_that.cloudCoverAtCapture,_that.windAtCapture,_that.guideRmsAtCapture,_that.sensorTempAtCapture,_that.capture);case SequencerEvent_SchedulerDecision() when schedulerDecision != null:
return schedulerDecision(_that.nodeId,_that.decisionCounter,_that.pickedTargetId,_that.pickedTargetName,_that.pickedScore,_that.scores);case SequencerEvent_IntegrationBudget() when integrationBudget != null:
return integrationBudget(_that.targetId,_that.filter,_that.completedSecs,_that.budgetSecs,_that.fraction,_that.budgetMet);case SequencerEvent_ExposureAdjusted() when exposureAdjusted != null:
return exposureAdjusted(_that.nodeId,_that.adaptedSecs,_that.nominalSecs,_that.skyBrightnessMag,_that.filter,_that.reason,_that.unchanged);case SequencerEvent_PhotometryFrame() when photometryFrame != null:
return photometryFrame(_that.nodeId,_that.targetDesignation,_that.referenceStars,_that.frame,_that.total,_that.filter,_that.exposureSecs,_that.airmass,_that.fwhmArcsec,_that.snr,_that.mjdObs,_that.frameStartUnix,_that.accepted,_that.rejectReason,_that.reduceLive,_that.applyDifferential);case SequencerEvent_PhotometryCadenceBroken() when photometryCadenceBroken != null:
return photometryCadenceBroken(_that.nodeId,_that.frame,_that.total,_that.gapSecs,_that.maxGapSecs,_that.cadenceBreaks);case SequencerEvent_PhotometrySummary() when photometrySummary != null:
return photometrySummary(_that.nodeId,_that.targetDesignation,_that.filter,_that.framesCaptured,_that.cadenceBreaks,_that.lastRejectReason);case SequencerEvent_Recovery() when recovery != null:
return recovery(_that.stage,_that.snapshot);case SequencerEvent_PluginNodeRequested() when pluginNodeRequested != null:
return pluginNodeRequested(_that.nodeId,_that.requestId,_that.pluginId,_that.nodeTypeId,_that.configJson,_that.displayName,_that.timeoutSecs);case SequencerEvent_PluginNodeProgress() when pluginNodeProgress != null:
return pluginNodeProgress(_that.nodeId,_that.pluginId,_that.nodeTypeId,_that.detailJson);case SequencerEvent_DecisionLogged() when decisionLogged != null:
return decisionLogged(_that.timestampIso,_that.category,_that.summary,_that.detailsJson,_that.nodeId,_that.sequenceRunId,_that.notice,_that.stop);case _:
  return null;

}
}

}

/// @nodoc


class SequencerEvent_Started extends SequencerEvent {
  const SequencerEvent_Started({required this.sequenceName, required this.calibrationOnly}): super._();
  

 final  String sequenceName;
/// The plan only takes calibration frames (darks, bias, flats) and
/// otherwise only cools, warms, parks or homes; dawn safing leaves
/// such a run alone.
 final  bool calibrationOnly;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SequencerEvent_StartedCopyWith<SequencerEvent_Started> get copyWith => _$SequencerEvent_StartedCopyWithImpl<SequencerEvent_Started>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SequencerEvent_Started&&(identical(other.sequenceName, sequenceName) || other.sequenceName == sequenceName)&&(identical(other.calibrationOnly, calibrationOnly) || other.calibrationOnly == calibrationOnly));
}


@override
int get hashCode => Object.hash(runtimeType,sequenceName,calibrationOnly);

@override
String toString() {
  return 'SequencerEvent.started(sequenceName: $sequenceName, calibrationOnly: $calibrationOnly)';
}


}

/// @nodoc
abstract mixin class $SequencerEvent_StartedCopyWith<$Res> implements $SequencerEventCopyWith<$Res> {
  factory $SequencerEvent_StartedCopyWith(SequencerEvent_Started value, $Res Function(SequencerEvent_Started) _then) = _$SequencerEvent_StartedCopyWithImpl;
@useResult
$Res call({
 String sequenceName, bool calibrationOnly
});




}
/// @nodoc
class _$SequencerEvent_StartedCopyWithImpl<$Res>
    implements $SequencerEvent_StartedCopyWith<$Res> {
  _$SequencerEvent_StartedCopyWithImpl(this._self, this._then);

  final SequencerEvent_Started _self;
  final $Res Function(SequencerEvent_Started) _then;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? sequenceName = null,Object? calibrationOnly = null,}) {
  return _then(SequencerEvent_Started(
sequenceName: null == sequenceName ? _self.sequenceName : sequenceName // ignore: cast_nullable_to_non_nullable
as String,calibrationOnly: null == calibrationOnly ? _self.calibrationOnly : calibrationOnly // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

/// @nodoc


class SequencerEvent_Paused extends SequencerEvent {
  const SequencerEvent_Paused({this.pauseCause, this.pauseDetail}): super._();
  

/// Why the run paused, when the executor knows.
 final  SequencerPauseCause? pauseCause;
/// The words that go with the cause (see [`SequencerPauseCause`]).
 final  String? pauseDetail;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SequencerEvent_PausedCopyWith<SequencerEvent_Paused> get copyWith => _$SequencerEvent_PausedCopyWithImpl<SequencerEvent_Paused>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SequencerEvent_Paused&&(identical(other.pauseCause, pauseCause) || other.pauseCause == pauseCause)&&(identical(other.pauseDetail, pauseDetail) || other.pauseDetail == pauseDetail));
}


@override
int get hashCode => Object.hash(runtimeType,pauseCause,pauseDetail);

@override
String toString() {
  return 'SequencerEvent.paused(pauseCause: $pauseCause, pauseDetail: $pauseDetail)';
}


}

/// @nodoc
abstract mixin class $SequencerEvent_PausedCopyWith<$Res> implements $SequencerEventCopyWith<$Res> {
  factory $SequencerEvent_PausedCopyWith(SequencerEvent_Paused value, $Res Function(SequencerEvent_Paused) _then) = _$SequencerEvent_PausedCopyWithImpl;
@useResult
$Res call({
 SequencerPauseCause? pauseCause, String? pauseDetail
});




}
/// @nodoc
class _$SequencerEvent_PausedCopyWithImpl<$Res>
    implements $SequencerEvent_PausedCopyWith<$Res> {
  _$SequencerEvent_PausedCopyWithImpl(this._self, this._then);

  final SequencerEvent_Paused _self;
  final $Res Function(SequencerEvent_Paused) _then;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? pauseCause = freezed,Object? pauseDetail = freezed,}) {
  return _then(SequencerEvent_Paused(
pauseCause: freezed == pauseCause ? _self.pauseCause : pauseCause // ignore: cast_nullable_to_non_nullable
as SequencerPauseCause?,pauseDetail: freezed == pauseDetail ? _self.pauseDetail : pauseDetail // ignore: cast_nullable_to_non_nullable
as String?,
  ));
}


}

/// @nodoc


class SequencerEvent_Resumed extends SequencerEvent {
  const SequencerEvent_Resumed(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SequencerEvent_Resumed);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'SequencerEvent.resumed()';
}


}




/// @nodoc


class SequencerEvent_RunEnding extends SequencerEvent {
  const SequencerEvent_RunEnding({required this.note}): super._();
  

 final  String note;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SequencerEvent_RunEndingCopyWith<SequencerEvent_RunEnding> get copyWith => _$SequencerEvent_RunEndingCopyWithImpl<SequencerEvent_RunEnding>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SequencerEvent_RunEnding&&(identical(other.note, note) || other.note == note));
}


@override
int get hashCode => Object.hash(runtimeType,note);

@override
String toString() {
  return 'SequencerEvent.runEnding(note: $note)';
}


}

/// @nodoc
abstract mixin class $SequencerEvent_RunEndingCopyWith<$Res> implements $SequencerEventCopyWith<$Res> {
  factory $SequencerEvent_RunEndingCopyWith(SequencerEvent_RunEnding value, $Res Function(SequencerEvent_RunEnding) _then) = _$SequencerEvent_RunEndingCopyWithImpl;
@useResult
$Res call({
 String note
});




}
/// @nodoc
class _$SequencerEvent_RunEndingCopyWithImpl<$Res>
    implements $SequencerEvent_RunEndingCopyWith<$Res> {
  _$SequencerEvent_RunEndingCopyWithImpl(this._self, this._then);

  final SequencerEvent_RunEnding _self;
  final $Res Function(SequencerEvent_RunEnding) _then;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? note = null,}) {
  return _then(SequencerEvent_RunEnding(
note: null == note ? _self.note : note // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class SequencerEvent_ActionHold extends SequencerEvent {
  const SequencerEvent_ActionHold({required this.held}): super._();
  

 final  bool held;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SequencerEvent_ActionHoldCopyWith<SequencerEvent_ActionHold> get copyWith => _$SequencerEvent_ActionHoldCopyWithImpl<SequencerEvent_ActionHold>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SequencerEvent_ActionHold&&(identical(other.held, held) || other.held == held));
}


@override
int get hashCode => Object.hash(runtimeType,held);

@override
String toString() {
  return 'SequencerEvent.actionHold(held: $held)';
}


}

/// @nodoc
abstract mixin class $SequencerEvent_ActionHoldCopyWith<$Res> implements $SequencerEventCopyWith<$Res> {
  factory $SequencerEvent_ActionHoldCopyWith(SequencerEvent_ActionHold value, $Res Function(SequencerEvent_ActionHold) _then) = _$SequencerEvent_ActionHoldCopyWithImpl;
@useResult
$Res call({
 bool held
});




}
/// @nodoc
class _$SequencerEvent_ActionHoldCopyWithImpl<$Res>
    implements $SequencerEvent_ActionHoldCopyWith<$Res> {
  _$SequencerEvent_ActionHoldCopyWithImpl(this._self, this._then);

  final SequencerEvent_ActionHold _self;
  final $Res Function(SequencerEvent_ActionHold) _then;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? held = null,}) {
  return _then(SequencerEvent_ActionHold(
held: null == held ? _self.held : held // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

/// @nodoc


class SequencerEvent_Stopped extends SequencerEvent {
  const SequencerEvent_Stopped({this.sequenceRunId}): super._();
  

/// The run this terminal belongs to, when the publisher knows it.
/// Episode identity for the dashboard's stop fold: without it a
/// bare terminal and a neighboring press are indistinguishable.
 final  PlatformInt64? sequenceRunId;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SequencerEvent_StoppedCopyWith<SequencerEvent_Stopped> get copyWith => _$SequencerEvent_StoppedCopyWithImpl<SequencerEvent_Stopped>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SequencerEvent_Stopped&&(identical(other.sequenceRunId, sequenceRunId) || other.sequenceRunId == sequenceRunId));
}


@override
int get hashCode => Object.hash(runtimeType,sequenceRunId);

@override
String toString() {
  return 'SequencerEvent.stopped(sequenceRunId: $sequenceRunId)';
}


}

/// @nodoc
abstract mixin class $SequencerEvent_StoppedCopyWith<$Res> implements $SequencerEventCopyWith<$Res> {
  factory $SequencerEvent_StoppedCopyWith(SequencerEvent_Stopped value, $Res Function(SequencerEvent_Stopped) _then) = _$SequencerEvent_StoppedCopyWithImpl;
@useResult
$Res call({
 PlatformInt64? sequenceRunId
});




}
/// @nodoc
class _$SequencerEvent_StoppedCopyWithImpl<$Res>
    implements $SequencerEvent_StoppedCopyWith<$Res> {
  _$SequencerEvent_StoppedCopyWithImpl(this._self, this._then);

  final SequencerEvent_Stopped _self;
  final $Res Function(SequencerEvent_Stopped) _then;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? sequenceRunId = freezed,}) {
  return _then(SequencerEvent_Stopped(
sequenceRunId: freezed == sequenceRunId ? _self.sequenceRunId : sequenceRunId // ignore: cast_nullable_to_non_nullable
as PlatformInt64?,
  ));
}


}

/// @nodoc


class SequencerEvent_Completed extends SequencerEvent {
  const SequencerEvent_Completed(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SequencerEvent_Completed);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'SequencerEvent.completed()';
}


}




/// @nodoc


class SequencerEvent_Failed extends SequencerEvent {
  const SequencerEvent_Failed({required this.error}): super._();
  

 final  String error;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SequencerEvent_FailedCopyWith<SequencerEvent_Failed> get copyWith => _$SequencerEvent_FailedCopyWithImpl<SequencerEvent_Failed>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SequencerEvent_Failed&&(identical(other.error, error) || other.error == error));
}


@override
int get hashCode => Object.hash(runtimeType,error);

@override
String toString() {
  return 'SequencerEvent.failed(error: $error)';
}


}

/// @nodoc
abstract mixin class $SequencerEvent_FailedCopyWith<$Res> implements $SequencerEventCopyWith<$Res> {
  factory $SequencerEvent_FailedCopyWith(SequencerEvent_Failed value, $Res Function(SequencerEvent_Failed) _then) = _$SequencerEvent_FailedCopyWithImpl;
@useResult
$Res call({
 String error
});




}
/// @nodoc
class _$SequencerEvent_FailedCopyWithImpl<$Res>
    implements $SequencerEvent_FailedCopyWith<$Res> {
  _$SequencerEvent_FailedCopyWithImpl(this._self, this._then);

  final SequencerEvent_Failed _self;
  final $Res Function(SequencerEvent_Failed) _then;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? error = null,}) {
  return _then(SequencerEvent_Failed(
error: null == error ? _self.error : error // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class SequencerEvent_NodeStarted extends SequencerEvent {
  const SequencerEvent_NodeStarted({required this.nodeId, required this.nodeName, this.nodeType, this.frameType}): super._();
  

 final  String nodeId;
/// The node's name: the one the operator gave it, else its id.
 final  String nodeName;
/// The node's type as a saved sequence spells it (`TakeExposure`,
/// `CenterTarget`, ...); `None` for a node the run's plan does not
/// hold.
 final  String? nodeType;
/// What an exposure node's frames are (`Light`, `Dark`, ... as the
/// FITS `IMAGETYP` spells it); `None` for any other node.
 final  String? frameType;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SequencerEvent_NodeStartedCopyWith<SequencerEvent_NodeStarted> get copyWith => _$SequencerEvent_NodeStartedCopyWithImpl<SequencerEvent_NodeStarted>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SequencerEvent_NodeStarted&&(identical(other.nodeId, nodeId) || other.nodeId == nodeId)&&(identical(other.nodeName, nodeName) || other.nodeName == nodeName)&&(identical(other.nodeType, nodeType) || other.nodeType == nodeType)&&(identical(other.frameType, frameType) || other.frameType == frameType));
}


@override
int get hashCode => Object.hash(runtimeType,nodeId,nodeName,nodeType,frameType);

@override
String toString() {
  return 'SequencerEvent.nodeStarted(nodeId: $nodeId, nodeName: $nodeName, nodeType: $nodeType, frameType: $frameType)';
}


}

/// @nodoc
abstract mixin class $SequencerEvent_NodeStartedCopyWith<$Res> implements $SequencerEventCopyWith<$Res> {
  factory $SequencerEvent_NodeStartedCopyWith(SequencerEvent_NodeStarted value, $Res Function(SequencerEvent_NodeStarted) _then) = _$SequencerEvent_NodeStartedCopyWithImpl;
@useResult
$Res call({
 String nodeId, String nodeName, String? nodeType, String? frameType
});




}
/// @nodoc
class _$SequencerEvent_NodeStartedCopyWithImpl<$Res>
    implements $SequencerEvent_NodeStartedCopyWith<$Res> {
  _$SequencerEvent_NodeStartedCopyWithImpl(this._self, this._then);

  final SequencerEvent_NodeStarted _self;
  final $Res Function(SequencerEvent_NodeStarted) _then;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? nodeId = null,Object? nodeName = null,Object? nodeType = freezed,Object? frameType = freezed,}) {
  return _then(SequencerEvent_NodeStarted(
nodeId: null == nodeId ? _self.nodeId : nodeId // ignore: cast_nullable_to_non_nullable
as String,nodeName: null == nodeName ? _self.nodeName : nodeName // ignore: cast_nullable_to_non_nullable
as String,nodeType: freezed == nodeType ? _self.nodeType : nodeType // ignore: cast_nullable_to_non_nullable
as String?,frameType: freezed == frameType ? _self.frameType : frameType // ignore: cast_nullable_to_non_nullable
as String?,
  ));
}


}

/// @nodoc


class SequencerEvent_NodeCompleted extends SequencerEvent {
  const SequencerEvent_NodeCompleted({required this.nodeId, required this.status}): super._();
  

 final  String nodeId;
/// Completion status: "success", "failed", "canceled", or "skipped"
 final  String status;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SequencerEvent_NodeCompletedCopyWith<SequencerEvent_NodeCompleted> get copyWith => _$SequencerEvent_NodeCompletedCopyWithImpl<SequencerEvent_NodeCompleted>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SequencerEvent_NodeCompleted&&(identical(other.nodeId, nodeId) || other.nodeId == nodeId)&&(identical(other.status, status) || other.status == status));
}


@override
int get hashCode => Object.hash(runtimeType,nodeId,status);

@override
String toString() {
  return 'SequencerEvent.nodeCompleted(nodeId: $nodeId, status: $status)';
}


}

/// @nodoc
abstract mixin class $SequencerEvent_NodeCompletedCopyWith<$Res> implements $SequencerEventCopyWith<$Res> {
  factory $SequencerEvent_NodeCompletedCopyWith(SequencerEvent_NodeCompleted value, $Res Function(SequencerEvent_NodeCompleted) _then) = _$SequencerEvent_NodeCompletedCopyWithImpl;
@useResult
$Res call({
 String nodeId, String status
});




}
/// @nodoc
class _$SequencerEvent_NodeCompletedCopyWithImpl<$Res>
    implements $SequencerEvent_NodeCompletedCopyWith<$Res> {
  _$SequencerEvent_NodeCompletedCopyWithImpl(this._self, this._then);

  final SequencerEvent_NodeCompleted _self;
  final $Res Function(SequencerEvent_NodeCompleted) _then;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? nodeId = null,Object? status = null,}) {
  return _then(SequencerEvent_NodeCompleted(
nodeId: null == nodeId ? _self.nodeId : nodeId // ignore: cast_nullable_to_non_nullable
as String,status: null == status ? _self.status : status // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class SequencerEvent_Progress extends SequencerEvent {
  const SequencerEvent_Progress({required this.current, required this.total}): super._();
  

 final  int current;
 final  int total;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SequencerEvent_ProgressCopyWith<SequencerEvent_Progress> get copyWith => _$SequencerEvent_ProgressCopyWithImpl<SequencerEvent_Progress>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SequencerEvent_Progress&&(identical(other.current, current) || other.current == current)&&(identical(other.total, total) || other.total == total));
}


@override
int get hashCode => Object.hash(runtimeType,current,total);

@override
String toString() {
  return 'SequencerEvent.progress(current: $current, total: $total)';
}


}

/// @nodoc
abstract mixin class $SequencerEvent_ProgressCopyWith<$Res> implements $SequencerEventCopyWith<$Res> {
  factory $SequencerEvent_ProgressCopyWith(SequencerEvent_Progress value, $Res Function(SequencerEvent_Progress) _then) = _$SequencerEvent_ProgressCopyWithImpl;
@useResult
$Res call({
 int current, int total
});




}
/// @nodoc
class _$SequencerEvent_ProgressCopyWithImpl<$Res>
    implements $SequencerEvent_ProgressCopyWith<$Res> {
  _$SequencerEvent_ProgressCopyWithImpl(this._self, this._then);

  final SequencerEvent_Progress _self;
  final $Res Function(SequencerEvent_Progress) _then;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? current = null,Object? total = null,}) {
  return _then(SequencerEvent_Progress(
current: null == current ? _self.current : current // ignore: cast_nullable_to_non_nullable
as int,total: null == total ? _self.total : total // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class SequencerEvent_TargetChanged extends SequencerEvent {
  const SequencerEvent_TargetChanged({required this.targetName, this.ra, this.dec}): super._();
  

 final  String targetName;
/// Right Ascension in hours (0-24), if available from the target header
 final  double? ra;
/// Declination in degrees (-90 to +90), if available from the target header
 final  double? dec;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SequencerEvent_TargetChangedCopyWith<SequencerEvent_TargetChanged> get copyWith => _$SequencerEvent_TargetChangedCopyWithImpl<SequencerEvent_TargetChanged>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SequencerEvent_TargetChanged&&(identical(other.targetName, targetName) || other.targetName == targetName)&&(identical(other.ra, ra) || other.ra == ra)&&(identical(other.dec, dec) || other.dec == dec));
}


@override
int get hashCode => Object.hash(runtimeType,targetName,ra,dec);

@override
String toString() {
  return 'SequencerEvent.targetChanged(targetName: $targetName, ra: $ra, dec: $dec)';
}


}

/// @nodoc
abstract mixin class $SequencerEvent_TargetChangedCopyWith<$Res> implements $SequencerEventCopyWith<$Res> {
  factory $SequencerEvent_TargetChangedCopyWith(SequencerEvent_TargetChanged value, $Res Function(SequencerEvent_TargetChanged) _then) = _$SequencerEvent_TargetChangedCopyWithImpl;
@useResult
$Res call({
 String targetName, double? ra, double? dec
});




}
/// @nodoc
class _$SequencerEvent_TargetChangedCopyWithImpl<$Res>
    implements $SequencerEvent_TargetChangedCopyWith<$Res> {
  _$SequencerEvent_TargetChangedCopyWithImpl(this._self, this._then);

  final SequencerEvent_TargetChanged _self;
  final $Res Function(SequencerEvent_TargetChanged) _then;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? targetName = null,Object? ra = freezed,Object? dec = freezed,}) {
  return _then(SequencerEvent_TargetChanged(
targetName: null == targetName ? _self.targetName : targetName // ignore: cast_nullable_to_non_nullable
as String,ra: freezed == ra ? _self.ra : ra // ignore: cast_nullable_to_non_nullable
as double?,dec: freezed == dec ? _self.dec : dec // ignore: cast_nullable_to_non_nullable
as double?,
  ));
}


}

/// @nodoc


class SequencerEvent_TargetCompleted extends SequencerEvent {
  const SequencerEvent_TargetCompleted({required this.targetName}): super._();
  

 final  String targetName;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SequencerEvent_TargetCompletedCopyWith<SequencerEvent_TargetCompleted> get copyWith => _$SequencerEvent_TargetCompletedCopyWithImpl<SequencerEvent_TargetCompleted>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SequencerEvent_TargetCompleted&&(identical(other.targetName, targetName) || other.targetName == targetName));
}


@override
int get hashCode => Object.hash(runtimeType,targetName);

@override
String toString() {
  return 'SequencerEvent.targetCompleted(targetName: $targetName)';
}


}

/// @nodoc
abstract mixin class $SequencerEvent_TargetCompletedCopyWith<$Res> implements $SequencerEventCopyWith<$Res> {
  factory $SequencerEvent_TargetCompletedCopyWith(SequencerEvent_TargetCompleted value, $Res Function(SequencerEvent_TargetCompleted) _then) = _$SequencerEvent_TargetCompletedCopyWithImpl;
@useResult
$Res call({
 String targetName
});




}
/// @nodoc
class _$SequencerEvent_TargetCompletedCopyWithImpl<$Res>
    implements $SequencerEvent_TargetCompletedCopyWith<$Res> {
  _$SequencerEvent_TargetCompletedCopyWithImpl(this._self, this._then);

  final SequencerEvent_TargetCompleted _self;
  final $Res Function(SequencerEvent_TargetCompleted) _then;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? targetName = null,}) {
  return _then(SequencerEvent_TargetCompleted(
targetName: null == targetName ? _self.targetName : targetName // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class SequencerEvent_ExposureStarted extends SequencerEvent {
  const SequencerEvent_ExposureStarted({required this.frame, required this.total, this.filter, required this.durationSecs}): super._();
  

 final  int frame;
 final  int total;
 final  String? filter;
 final  double durationSecs;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SequencerEvent_ExposureStartedCopyWith<SequencerEvent_ExposureStarted> get copyWith => _$SequencerEvent_ExposureStartedCopyWithImpl<SequencerEvent_ExposureStarted>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SequencerEvent_ExposureStarted&&(identical(other.frame, frame) || other.frame == frame)&&(identical(other.total, total) || other.total == total)&&(identical(other.filter, filter) || other.filter == filter)&&(identical(other.durationSecs, durationSecs) || other.durationSecs == durationSecs));
}


@override
int get hashCode => Object.hash(runtimeType,frame,total,filter,durationSecs);

@override
String toString() {
  return 'SequencerEvent.exposureStarted(frame: $frame, total: $total, filter: $filter, durationSecs: $durationSecs)';
}


}

/// @nodoc
abstract mixin class $SequencerEvent_ExposureStartedCopyWith<$Res> implements $SequencerEventCopyWith<$Res> {
  factory $SequencerEvent_ExposureStartedCopyWith(SequencerEvent_ExposureStarted value, $Res Function(SequencerEvent_ExposureStarted) _then) = _$SequencerEvent_ExposureStartedCopyWithImpl;
@useResult
$Res call({
 int frame, int total, String? filter, double durationSecs
});




}
/// @nodoc
class _$SequencerEvent_ExposureStartedCopyWithImpl<$Res>
    implements $SequencerEvent_ExposureStartedCopyWith<$Res> {
  _$SequencerEvent_ExposureStartedCopyWithImpl(this._self, this._then);

  final SequencerEvent_ExposureStarted _self;
  final $Res Function(SequencerEvent_ExposureStarted) _then;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? frame = null,Object? total = null,Object? filter = freezed,Object? durationSecs = null,}) {
  return _then(SequencerEvent_ExposureStarted(
frame: null == frame ? _self.frame : frame // ignore: cast_nullable_to_non_nullable
as int,total: null == total ? _self.total : total // ignore: cast_nullable_to_non_nullable
as int,filter: freezed == filter ? _self.filter : filter // ignore: cast_nullable_to_non_nullable
as String?,durationSecs: null == durationSecs ? _self.durationSecs : durationSecs // ignore: cast_nullable_to_non_nullable
as double,
  ));
}


}

/// @nodoc


class SequencerEvent_ExposureCompleted extends SequencerEvent {
  const SequencerEvent_ExposureCompleted({required this.frame, required this.total, required this.durationSecs}): super._();
  

 final  int frame;
 final  int total;
 final  double durationSecs;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SequencerEvent_ExposureCompletedCopyWith<SequencerEvent_ExposureCompleted> get copyWith => _$SequencerEvent_ExposureCompletedCopyWithImpl<SequencerEvent_ExposureCompleted>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SequencerEvent_ExposureCompleted&&(identical(other.frame, frame) || other.frame == frame)&&(identical(other.total, total) || other.total == total)&&(identical(other.durationSecs, durationSecs) || other.durationSecs == durationSecs));
}


@override
int get hashCode => Object.hash(runtimeType,frame,total,durationSecs);

@override
String toString() {
  return 'SequencerEvent.exposureCompleted(frame: $frame, total: $total, durationSecs: $durationSecs)';
}


}

/// @nodoc
abstract mixin class $SequencerEvent_ExposureCompletedCopyWith<$Res> implements $SequencerEventCopyWith<$Res> {
  factory $SequencerEvent_ExposureCompletedCopyWith(SequencerEvent_ExposureCompleted value, $Res Function(SequencerEvent_ExposureCompleted) _then) = _$SequencerEvent_ExposureCompletedCopyWithImpl;
@useResult
$Res call({
 int frame, int total, double durationSecs
});




}
/// @nodoc
class _$SequencerEvent_ExposureCompletedCopyWithImpl<$Res>
    implements $SequencerEvent_ExposureCompletedCopyWith<$Res> {
  _$SequencerEvent_ExposureCompletedCopyWithImpl(this._self, this._then);

  final SequencerEvent_ExposureCompleted _self;
  final $Res Function(SequencerEvent_ExposureCompleted) _then;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? frame = null,Object? total = null,Object? durationSecs = null,}) {
  return _then(SequencerEvent_ExposureCompleted(
frame: null == frame ? _self.frame : frame // ignore: cast_nullable_to_non_nullable
as int,total: null == total ? _self.total : total // ignore: cast_nullable_to_non_nullable
as int,durationSecs: null == durationSecs ? _self.durationSecs : durationSecs // ignore: cast_nullable_to_non_nullable
as double,
  ));
}


}

/// @nodoc


class SequencerEvent_Error extends SequencerEvent {
  const SequencerEvent_Error({required this.message, required this.kind, this.notice}): super._();
  

 final  String message;
 final  SequencerErrorKind kind;
/// Set on the warning line of a happening its decision row announces.
 final  SequencerNotice? notice;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SequencerEvent_ErrorCopyWith<SequencerEvent_Error> get copyWith => _$SequencerEvent_ErrorCopyWithImpl<SequencerEvent_Error>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SequencerEvent_Error&&(identical(other.message, message) || other.message == message)&&(identical(other.kind, kind) || other.kind == kind)&&(identical(other.notice, notice) || other.notice == notice));
}


@override
int get hashCode => Object.hash(runtimeType,message,kind,notice);

@override
String toString() {
  return 'SequencerEvent.error(message: $message, kind: $kind, notice: $notice)';
}


}

/// @nodoc
abstract mixin class $SequencerEvent_ErrorCopyWith<$Res> implements $SequencerEventCopyWith<$Res> {
  factory $SequencerEvent_ErrorCopyWith(SequencerEvent_Error value, $Res Function(SequencerEvent_Error) _then) = _$SequencerEvent_ErrorCopyWithImpl;
@useResult
$Res call({
 String message, SequencerErrorKind kind, SequencerNotice? notice
});


$SequencerNoticeCopyWith<$Res>? get notice;

}
/// @nodoc
class _$SequencerEvent_ErrorCopyWithImpl<$Res>
    implements $SequencerEvent_ErrorCopyWith<$Res> {
  _$SequencerEvent_ErrorCopyWithImpl(this._self, this._then);

  final SequencerEvent_Error _self;
  final $Res Function(SequencerEvent_Error) _then;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? message = null,Object? kind = null,Object? notice = freezed,}) {
  return _then(SequencerEvent_Error(
message: null == message ? _self.message : message // ignore: cast_nullable_to_non_nullable
as String,kind: null == kind ? _self.kind : kind // ignore: cast_nullable_to_non_nullable
as SequencerErrorKind,notice: freezed == notice ? _self.notice : notice // ignore: cast_nullable_to_non_nullable
as SequencerNotice?,
  ));
}

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@override
@pragma('vm:prefer-inline')
$SequencerNoticeCopyWith<$Res>? get notice {
    if (_self.notice == null) {
    return null;
  }

  return $SequencerNoticeCopyWith<$Res>(_self.notice!, (value) {
    return _then(_self.copyWith(notice: value));
  });
}
}

/// @nodoc


class SequencerEvent_MeridianFlipOutcome extends SequencerEvent {
  const SequencerEvent_MeridianFlipOutcome({required this.outcome, required this.targetName, required this.newPierSide, required this.durationSecs, required this.attempts, required final  List<String> failedSteps, this.error, this.actionTaken}): _failedSteps = failedSteps,super._();
  

 final  FlipOutcome outcome;
/// Target the flip was performed for.
 final  String targetName;
/// Pier side reported after the flip (`East` / `West` / `Unknown`).
 final  String newPierSide;
/// Wall-clock seconds for the whole flip, retries included.
 final  double durationSecs;
/// Attempts made; `> 1` means the flip was DEGRADED.
 final  int attempts;
/// One `"<step>: <error>"` per failed attempt, oldest first.
 final  List<String> _failedSteps;
/// One `"<step>: <error>"` per failed attempt, oldest first.
 List<String> get failedSteps {
  if (_failedSteps is EqualUnmodifiableListView) return _failedSteps;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_failedSteps);
}

/// Terminal error. `None` on a clean success.
 final  String? error;
/// Failure action executed (`"PauseAndAlert"` / `"AbortAndPark"`).
 final  String? actionTaken;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SequencerEvent_MeridianFlipOutcomeCopyWith<SequencerEvent_MeridianFlipOutcome> get copyWith => _$SequencerEvent_MeridianFlipOutcomeCopyWithImpl<SequencerEvent_MeridianFlipOutcome>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SequencerEvent_MeridianFlipOutcome&&(identical(other.outcome, outcome) || other.outcome == outcome)&&(identical(other.targetName, targetName) || other.targetName == targetName)&&(identical(other.newPierSide, newPierSide) || other.newPierSide == newPierSide)&&(identical(other.durationSecs, durationSecs) || other.durationSecs == durationSecs)&&(identical(other.attempts, attempts) || other.attempts == attempts)&&const DeepCollectionEquality().equals(other._failedSteps, _failedSteps)&&(identical(other.error, error) || other.error == error)&&(identical(other.actionTaken, actionTaken) || other.actionTaken == actionTaken));
}


@override
int get hashCode => Object.hash(runtimeType,outcome,targetName,newPierSide,durationSecs,attempts,const DeepCollectionEquality().hash(_failedSteps),error,actionTaken);

@override
String toString() {
  return 'SequencerEvent.meridianFlipOutcome(outcome: $outcome, targetName: $targetName, newPierSide: $newPierSide, durationSecs: $durationSecs, attempts: $attempts, failedSteps: $failedSteps, error: $error, actionTaken: $actionTaken)';
}


}

/// @nodoc
abstract mixin class $SequencerEvent_MeridianFlipOutcomeCopyWith<$Res> implements $SequencerEventCopyWith<$Res> {
  factory $SequencerEvent_MeridianFlipOutcomeCopyWith(SequencerEvent_MeridianFlipOutcome value, $Res Function(SequencerEvent_MeridianFlipOutcome) _then) = _$SequencerEvent_MeridianFlipOutcomeCopyWithImpl;
@useResult
$Res call({
 FlipOutcome outcome, String targetName, String newPierSide, double durationSecs, int attempts, List<String> failedSteps, String? error, String? actionTaken
});




}
/// @nodoc
class _$SequencerEvent_MeridianFlipOutcomeCopyWithImpl<$Res>
    implements $SequencerEvent_MeridianFlipOutcomeCopyWith<$Res> {
  _$SequencerEvent_MeridianFlipOutcomeCopyWithImpl(this._self, this._then);

  final SequencerEvent_MeridianFlipOutcome _self;
  final $Res Function(SequencerEvent_MeridianFlipOutcome) _then;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? outcome = null,Object? targetName = null,Object? newPierSide = null,Object? durationSecs = null,Object? attempts = null,Object? failedSteps = null,Object? error = freezed,Object? actionTaken = freezed,}) {
  return _then(SequencerEvent_MeridianFlipOutcome(
outcome: null == outcome ? _self.outcome : outcome // ignore: cast_nullable_to_non_nullable
as FlipOutcome,targetName: null == targetName ? _self.targetName : targetName // ignore: cast_nullable_to_non_nullable
as String,newPierSide: null == newPierSide ? _self.newPierSide : newPierSide // ignore: cast_nullable_to_non_nullable
as String,durationSecs: null == durationSecs ? _self.durationSecs : durationSecs // ignore: cast_nullable_to_non_nullable
as double,attempts: null == attempts ? _self.attempts : attempts // ignore: cast_nullable_to_non_nullable
as int,failedSteps: null == failedSteps ? _self._failedSteps : failedSteps // ignore: cast_nullable_to_non_nullable
as List<String>,error: freezed == error ? _self.error : error // ignore: cast_nullable_to_non_nullable
as String?,actionTaken: freezed == actionTaken ? _self.actionTaken : actionTaken // ignore: cast_nullable_to_non_nullable
as String?,
  ));
}


}

/// @nodoc


class SequencerEvent_TriggerFired extends SequencerEvent {
  const SequencerEvent_TriggerFired({required this.triggerId, required this.triggerName, required this.action, this.nightEnd}): super._();
  

/// Unique trigger identifier
 final  String triggerId;
/// Human-readable trigger name
 final  String triggerName;
 final  SequencerTriggerAction action;
/// Why a park under this trigger ends the night; `None` when it does
/// not end the night.
 final  SequencerNightEnd? nightEnd;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SequencerEvent_TriggerFiredCopyWith<SequencerEvent_TriggerFired> get copyWith => _$SequencerEvent_TriggerFiredCopyWithImpl<SequencerEvent_TriggerFired>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SequencerEvent_TriggerFired&&(identical(other.triggerId, triggerId) || other.triggerId == triggerId)&&(identical(other.triggerName, triggerName) || other.triggerName == triggerName)&&(identical(other.action, action) || other.action == action)&&(identical(other.nightEnd, nightEnd) || other.nightEnd == nightEnd));
}


@override
int get hashCode => Object.hash(runtimeType,triggerId,triggerName,action,nightEnd);

@override
String toString() {
  return 'SequencerEvent.triggerFired(triggerId: $triggerId, triggerName: $triggerName, action: $action, nightEnd: $nightEnd)';
}


}

/// @nodoc
abstract mixin class $SequencerEvent_TriggerFiredCopyWith<$Res> implements $SequencerEventCopyWith<$Res> {
  factory $SequencerEvent_TriggerFiredCopyWith(SequencerEvent_TriggerFired value, $Res Function(SequencerEvent_TriggerFired) _then) = _$SequencerEvent_TriggerFiredCopyWithImpl;
@useResult
$Res call({
 String triggerId, String triggerName, SequencerTriggerAction action, SequencerNightEnd? nightEnd
});




}
/// @nodoc
class _$SequencerEvent_TriggerFiredCopyWithImpl<$Res>
    implements $SequencerEvent_TriggerFiredCopyWith<$Res> {
  _$SequencerEvent_TriggerFiredCopyWithImpl(this._self, this._then);

  final SequencerEvent_TriggerFired _self;
  final $Res Function(SequencerEvent_TriggerFired) _then;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? triggerId = null,Object? triggerName = null,Object? action = null,Object? nightEnd = freezed,}) {
  return _then(SequencerEvent_TriggerFired(
triggerId: null == triggerId ? _self.triggerId : triggerId // ignore: cast_nullable_to_non_nullable
as String,triggerName: null == triggerName ? _self.triggerName : triggerName // ignore: cast_nullable_to_non_nullable
as String,action: null == action ? _self.action : action // ignore: cast_nullable_to_non_nullable
as SequencerTriggerAction,nightEnd: freezed == nightEnd ? _self.nightEnd : nightEnd // ignore: cast_nullable_to_non_nullable
as SequencerNightEnd?,
  ));
}


}

/// @nodoc


class SequencerEvent_InstructionProgress extends SequencerEvent {
  const SequencerEvent_InstructionProgress({required this.nodeId, required this.instruction, required this.progressPercent, required this.detail, required this.report}): super._();
  

/// Node ID for mapping progress to the correct tree node
 final  String nodeId;
/// Name of the instruction (e.g., "Cool Camera", "Autofocus")
 final  String instruction;
/// Progress percentage (0.0 to 100.0)
 final  double progressPercent;
/// The step's words, as the run's line and the node row show them.
 final  String detail;
/// What the step reports, by kind.
 final  InstructionProgressDetail report;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SequencerEvent_InstructionProgressCopyWith<SequencerEvent_InstructionProgress> get copyWith => _$SequencerEvent_InstructionProgressCopyWithImpl<SequencerEvent_InstructionProgress>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SequencerEvent_InstructionProgress&&(identical(other.nodeId, nodeId) || other.nodeId == nodeId)&&(identical(other.instruction, instruction) || other.instruction == instruction)&&(identical(other.progressPercent, progressPercent) || other.progressPercent == progressPercent)&&(identical(other.detail, detail) || other.detail == detail)&&(identical(other.report, report) || other.report == report));
}


@override
int get hashCode => Object.hash(runtimeType,nodeId,instruction,progressPercent,detail,report);

@override
String toString() {
  return 'SequencerEvent.instructionProgress(nodeId: $nodeId, instruction: $instruction, progressPercent: $progressPercent, detail: $detail, report: $report)';
}


}

/// @nodoc
abstract mixin class $SequencerEvent_InstructionProgressCopyWith<$Res> implements $SequencerEventCopyWith<$Res> {
  factory $SequencerEvent_InstructionProgressCopyWith(SequencerEvent_InstructionProgress value, $Res Function(SequencerEvent_InstructionProgress) _then) = _$SequencerEvent_InstructionProgressCopyWithImpl;
@useResult
$Res call({
 String nodeId, String instruction, double progressPercent, String detail, InstructionProgressDetail report
});


$InstructionProgressDetailCopyWith<$Res> get report;

}
/// @nodoc
class _$SequencerEvent_InstructionProgressCopyWithImpl<$Res>
    implements $SequencerEvent_InstructionProgressCopyWith<$Res> {
  _$SequencerEvent_InstructionProgressCopyWithImpl(this._self, this._then);

  final SequencerEvent_InstructionProgress _self;
  final $Res Function(SequencerEvent_InstructionProgress) _then;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? nodeId = null,Object? instruction = null,Object? progressPercent = null,Object? detail = null,Object? report = null,}) {
  return _then(SequencerEvent_InstructionProgress(
nodeId: null == nodeId ? _self.nodeId : nodeId // ignore: cast_nullable_to_non_nullable
as String,instruction: null == instruction ? _self.instruction : instruction // ignore: cast_nullable_to_non_nullable
as String,progressPercent: null == progressPercent ? _self.progressPercent : progressPercent // ignore: cast_nullable_to_non_nullable
as double,detail: null == detail ? _self.detail : detail // ignore: cast_nullable_to_non_nullable
as String,report: null == report ? _self.report : report // ignore: cast_nullable_to_non_nullable
as InstructionProgressDetail,
  ));
}

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@override
@pragma('vm:prefer-inline')
$InstructionProgressDetailCopyWith<$Res> get report {
  
  return $InstructionProgressDetailCopyWith<$Res>(_self.report, (value) {
    return _then(_self.copyWith(report: value));
  });
}
}

/// @nodoc


class SequencerEvent_DitherPerformed extends SequencerEvent {
  const SequencerEvent_DitherPerformed({this.nodeId}): super._();
  

 final  String? nodeId;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SequencerEvent_DitherPerformedCopyWith<SequencerEvent_DitherPerformed> get copyWith => _$SequencerEvent_DitherPerformedCopyWithImpl<SequencerEvent_DitherPerformed>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SequencerEvent_DitherPerformed&&(identical(other.nodeId, nodeId) || other.nodeId == nodeId));
}


@override
int get hashCode => Object.hash(runtimeType,nodeId);

@override
String toString() {
  return 'SequencerEvent.ditherPerformed(nodeId: $nodeId)';
}


}

/// @nodoc
abstract mixin class $SequencerEvent_DitherPerformedCopyWith<$Res> implements $SequencerEventCopyWith<$Res> {
  factory $SequencerEvent_DitherPerformedCopyWith(SequencerEvent_DitherPerformed value, $Res Function(SequencerEvent_DitherPerformed) _then) = _$SequencerEvent_DitherPerformedCopyWithImpl;
@useResult
$Res call({
 String? nodeId
});




}
/// @nodoc
class _$SequencerEvent_DitherPerformedCopyWithImpl<$Res>
    implements $SequencerEvent_DitherPerformedCopyWith<$Res> {
  _$SequencerEvent_DitherPerformedCopyWithImpl(this._self, this._then);

  final SequencerEvent_DitherPerformed _self;
  final $Res Function(SequencerEvent_DitherPerformed) _then;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? nodeId = freezed,}) {
  return _then(SequencerEvent_DitherPerformed(
nodeId: freezed == nodeId ? _self.nodeId : nodeId // ignore: cast_nullable_to_non_nullable
as String?,
  ));
}


}

/// @nodoc


class SequencerEvent_FrameWatchReport extends SequencerEvent {
  const SequencerEvent_FrameWatchReport({required this.kind, required this.payloadJson}): super._();
  

 final  String kind;
 final  String payloadJson;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SequencerEvent_FrameWatchReportCopyWith<SequencerEvent_FrameWatchReport> get copyWith => _$SequencerEvent_FrameWatchReportCopyWithImpl<SequencerEvent_FrameWatchReport>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SequencerEvent_FrameWatchReport&&(identical(other.kind, kind) || other.kind == kind)&&(identical(other.payloadJson, payloadJson) || other.payloadJson == payloadJson));
}


@override
int get hashCode => Object.hash(runtimeType,kind,payloadJson);

@override
String toString() {
  return 'SequencerEvent.frameWatchReport(kind: $kind, payloadJson: $payloadJson)';
}


}

/// @nodoc
abstract mixin class $SequencerEvent_FrameWatchReportCopyWith<$Res> implements $SequencerEventCopyWith<$Res> {
  factory $SequencerEvent_FrameWatchReportCopyWith(SequencerEvent_FrameWatchReport value, $Res Function(SequencerEvent_FrameWatchReport) _then) = _$SequencerEvent_FrameWatchReportCopyWithImpl;
@useResult
$Res call({
 String kind, String payloadJson
});




}
/// @nodoc
class _$SequencerEvent_FrameWatchReportCopyWithImpl<$Res>
    implements $SequencerEvent_FrameWatchReportCopyWith<$Res> {
  _$SequencerEvent_FrameWatchReportCopyWithImpl(this._self, this._then);

  final SequencerEvent_FrameWatchReport _self;
  final $Res Function(SequencerEvent_FrameWatchReport) _then;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? kind = null,Object? payloadJson = null,}) {
  return _then(SequencerEvent_FrameWatchReport(
kind: null == kind ? _self.kind : kind // ignore: cast_nullable_to_non_nullable
as String,payloadJson: null == payloadJson ? _self.payloadJson : payloadJson // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class SequencerEvent_DepthGoalCompleted extends SequencerEvent {
  const SequencerEvent_DepthGoalCompleted({required this.nodeId, required this.filterName, required this.goalId, required this.revision, required this.evidenceFrames, required this.confirmationFrames, required this.score, required this.threshold}): super._();
  

 final  String nodeId;
 final  String filterName;
 final  String goalId;
 final  BigInt revision;
 final  int evidenceFrames;
 final  int confirmationFrames;
 final  double score;
 final  double threshold;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SequencerEvent_DepthGoalCompletedCopyWith<SequencerEvent_DepthGoalCompleted> get copyWith => _$SequencerEvent_DepthGoalCompletedCopyWithImpl<SequencerEvent_DepthGoalCompleted>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SequencerEvent_DepthGoalCompleted&&(identical(other.nodeId, nodeId) || other.nodeId == nodeId)&&(identical(other.filterName, filterName) || other.filterName == filterName)&&(identical(other.goalId, goalId) || other.goalId == goalId)&&(identical(other.revision, revision) || other.revision == revision)&&(identical(other.evidenceFrames, evidenceFrames) || other.evidenceFrames == evidenceFrames)&&(identical(other.confirmationFrames, confirmationFrames) || other.confirmationFrames == confirmationFrames)&&(identical(other.score, score) || other.score == score)&&(identical(other.threshold, threshold) || other.threshold == threshold));
}


@override
int get hashCode => Object.hash(runtimeType,nodeId,filterName,goalId,revision,evidenceFrames,confirmationFrames,score,threshold);

@override
String toString() {
  return 'SequencerEvent.depthGoalCompleted(nodeId: $nodeId, filterName: $filterName, goalId: $goalId, revision: $revision, evidenceFrames: $evidenceFrames, confirmationFrames: $confirmationFrames, score: $score, threshold: $threshold)';
}


}

/// @nodoc
abstract mixin class $SequencerEvent_DepthGoalCompletedCopyWith<$Res> implements $SequencerEventCopyWith<$Res> {
  factory $SequencerEvent_DepthGoalCompletedCopyWith(SequencerEvent_DepthGoalCompleted value, $Res Function(SequencerEvent_DepthGoalCompleted) _then) = _$SequencerEvent_DepthGoalCompletedCopyWithImpl;
@useResult
$Res call({
 String nodeId, String filterName, String goalId, BigInt revision, int evidenceFrames, int confirmationFrames, double score, double threshold
});




}
/// @nodoc
class _$SequencerEvent_DepthGoalCompletedCopyWithImpl<$Res>
    implements $SequencerEvent_DepthGoalCompletedCopyWith<$Res> {
  _$SequencerEvent_DepthGoalCompletedCopyWithImpl(this._self, this._then);

  final SequencerEvent_DepthGoalCompleted _self;
  final $Res Function(SequencerEvent_DepthGoalCompleted) _then;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? nodeId = null,Object? filterName = null,Object? goalId = null,Object? revision = null,Object? evidenceFrames = null,Object? confirmationFrames = null,Object? score = null,Object? threshold = null,}) {
  return _then(SequencerEvent_DepthGoalCompleted(
nodeId: null == nodeId ? _self.nodeId : nodeId // ignore: cast_nullable_to_non_nullable
as String,filterName: null == filterName ? _self.filterName : filterName // ignore: cast_nullable_to_non_nullable
as String,goalId: null == goalId ? _self.goalId : goalId // ignore: cast_nullable_to_non_nullable
as String,revision: null == revision ? _self.revision : revision // ignore: cast_nullable_to_non_nullable
as BigInt,evidenceFrames: null == evidenceFrames ? _self.evidenceFrames : evidenceFrames // ignore: cast_nullable_to_non_nullable
as int,confirmationFrames: null == confirmationFrames ? _self.confirmationFrames : confirmationFrames // ignore: cast_nullable_to_non_nullable
as int,score: null == score ? _self.score : score // ignore: cast_nullable_to_non_nullable
as double,threshold: null == threshold ? _self.threshold : threshold // ignore: cast_nullable_to_non_nullable
as double,
  ));
}


}

/// @nodoc


class SequencerEvent_FrameAccepted extends SequencerEvent {
  const SequencerEvent_FrameAccepted({required this.nodeId, required this.frame, required this.total, this.hfr, this.eccentricity, this.starCount, required this.acceptedTotal, required this.rejectedTotal, this.savePath, required this.capture}): super._();
  

 final  String nodeId;
/// 1-based frame index within the current TakeExposure burst.
 final  int frame;
 final  int total;
 final  double? hfr;
 final  double? eccentricity;
 final  int? starCount;
/// Running count of accepted frames for the whole run.
 final  int acceptedTotal;
/// Running count of rejected frames for the whole run.
 final  int rejectedTotal;
/// on-disk save path of the accepted frame, so
/// the thumbnail strip can render an inline preview of
/// accepted frames the same way it already does for rejected
/// frames via `FrameRejected.reject_path`. `None` for legacy /
/// non-grading emit sites that did not thread the path through.
 final  String? savePath;
/// Per-frame capture truth, taken from the `FrameContext` the FITS
/// writer stamped this frame's header from. Dart persists it straight
/// into `captured_images`, which is why the row and the file agree:
/// both are written from one struct rather than two independent
/// reconstructions of the same exposure.
 final  FrameCaptureMetadata capture;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SequencerEvent_FrameAcceptedCopyWith<SequencerEvent_FrameAccepted> get copyWith => _$SequencerEvent_FrameAcceptedCopyWithImpl<SequencerEvent_FrameAccepted>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SequencerEvent_FrameAccepted&&(identical(other.nodeId, nodeId) || other.nodeId == nodeId)&&(identical(other.frame, frame) || other.frame == frame)&&(identical(other.total, total) || other.total == total)&&(identical(other.hfr, hfr) || other.hfr == hfr)&&(identical(other.eccentricity, eccentricity) || other.eccentricity == eccentricity)&&(identical(other.starCount, starCount) || other.starCount == starCount)&&(identical(other.acceptedTotal, acceptedTotal) || other.acceptedTotal == acceptedTotal)&&(identical(other.rejectedTotal, rejectedTotal) || other.rejectedTotal == rejectedTotal)&&(identical(other.savePath, savePath) || other.savePath == savePath)&&(identical(other.capture, capture) || other.capture == capture));
}


@override
int get hashCode => Object.hash(runtimeType,nodeId,frame,total,hfr,eccentricity,starCount,acceptedTotal,rejectedTotal,savePath,capture);

@override
String toString() {
  return 'SequencerEvent.frameAccepted(nodeId: $nodeId, frame: $frame, total: $total, hfr: $hfr, eccentricity: $eccentricity, starCount: $starCount, acceptedTotal: $acceptedTotal, rejectedTotal: $rejectedTotal, savePath: $savePath, capture: $capture)';
}


}

/// @nodoc
abstract mixin class $SequencerEvent_FrameAcceptedCopyWith<$Res> implements $SequencerEventCopyWith<$Res> {
  factory $SequencerEvent_FrameAcceptedCopyWith(SequencerEvent_FrameAccepted value, $Res Function(SequencerEvent_FrameAccepted) _then) = _$SequencerEvent_FrameAcceptedCopyWithImpl;
@useResult
$Res call({
 String nodeId, int frame, int total, double? hfr, double? eccentricity, int? starCount, int acceptedTotal, int rejectedTotal, String? savePath, FrameCaptureMetadata capture
});




}
/// @nodoc
class _$SequencerEvent_FrameAcceptedCopyWithImpl<$Res>
    implements $SequencerEvent_FrameAcceptedCopyWith<$Res> {
  _$SequencerEvent_FrameAcceptedCopyWithImpl(this._self, this._then);

  final SequencerEvent_FrameAccepted _self;
  final $Res Function(SequencerEvent_FrameAccepted) _then;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? nodeId = null,Object? frame = null,Object? total = null,Object? hfr = freezed,Object? eccentricity = freezed,Object? starCount = freezed,Object? acceptedTotal = null,Object? rejectedTotal = null,Object? savePath = freezed,Object? capture = null,}) {
  return _then(SequencerEvent_FrameAccepted(
nodeId: null == nodeId ? _self.nodeId : nodeId // ignore: cast_nullable_to_non_nullable
as String,frame: null == frame ? _self.frame : frame // ignore: cast_nullable_to_non_nullable
as int,total: null == total ? _self.total : total // ignore: cast_nullable_to_non_nullable
as int,hfr: freezed == hfr ? _self.hfr : hfr // ignore: cast_nullable_to_non_nullable
as double?,eccentricity: freezed == eccentricity ? _self.eccentricity : eccentricity // ignore: cast_nullable_to_non_nullable
as double?,starCount: freezed == starCount ? _self.starCount : starCount // ignore: cast_nullable_to_non_nullable
as int?,acceptedTotal: null == acceptedTotal ? _self.acceptedTotal : acceptedTotal // ignore: cast_nullable_to_non_nullable
as int,rejectedTotal: null == rejectedTotal ? _self.rejectedTotal : rejectedTotal // ignore: cast_nullable_to_non_nullable
as int,savePath: freezed == savePath ? _self.savePath : savePath // ignore: cast_nullable_to_non_nullable
as String?,capture: null == capture ? _self.capture : capture // ignore: cast_nullable_to_non_nullable
as FrameCaptureMetadata,
  ));
}


}

/// @nodoc


class SequencerEvent_FrameRejected extends SequencerEvent {
  const SequencerEvent_FrameRejected({required this.nodeId, required this.frame, required this.total, required this.reason, this.hfr, this.eccentricity, this.starCount, required this.rejectPath, required this.consecutiveRejects, required this.acceptedTotal, required this.rejectedTotal, this.likelyCauseLabel, required final  List<String> evidence, this.skyBrightnessAtCapture, this.cloudCoverAtCapture, this.windAtCapture, this.guideRmsAtCapture, this.sensorTempAtCapture, required this.capture}): _evidence = evidence,super._();
  

 final  String nodeId;
 final  int frame;
 final  int total;
 final  String reason;
 final  double? hfr;
 final  double? eccentricity;
 final  int? starCount;
 final  String rejectPath;
/// Running consecutive-rejects counter. When this reaches the
/// configured `max_consecutive_rejects`, the operator is notified
/// once for the streak; the run carries on.
 final  int consecutiveRejects;
 final  int acceptedTotal;
 final  int rejectedTotal;
/// Classified cause label (wire-stable snake_case string from
/// `LikelyCause::label()`). `None` when the classifier was not
/// consulted or could not pick a single best guess. Dart maps
/// this back to its `LikelyCause` enum via
/// `LikelyCauseExt.fromLabel`.
 final  String? likelyCauseLabel;
/// Human-readable evidence bullets the dashboard surfaces in
/// the Forensics panel and Frame Detail dialog. Empty list
/// when no telemetry was available.
 final  List<String> _evidence;
/// Human-readable evidence bullets the dashboard surfaces in
/// the Forensics panel and Frame Detail dialog. Empty list
/// when no telemetry was available.
 List<String> get evidence {
  if (_evidence is EqualUnmodifiableListView) return _evidence;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_evidence);
}

/// Sky brightness reading at capture time (mag/arcsec²).
 final  double? skyBrightnessAtCapture;
/// Cloud cover percentage (0-100) at capture time.
 final  double? cloudCoverAtCapture;
/// Wind speed at capture time (km/h). `None` when no weather
/// feed is wired through to the sequencer.
 final  double? windAtCapture;
/// Guide RMS (arc-seconds) sampled at capture time.
 final  double? guideRmsAtCapture;
/// Sensor temperature (°C) at capture time.
 final  double? sensorTempAtCapture;
/// Per-frame capture truth — see [`SequencerEvent::FrameAccepted`].
/// A rejected frame is still on disk and still gets a row, so it is
/// stamped from the same struct.
 final  FrameCaptureMetadata capture;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SequencerEvent_FrameRejectedCopyWith<SequencerEvent_FrameRejected> get copyWith => _$SequencerEvent_FrameRejectedCopyWithImpl<SequencerEvent_FrameRejected>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SequencerEvent_FrameRejected&&(identical(other.nodeId, nodeId) || other.nodeId == nodeId)&&(identical(other.frame, frame) || other.frame == frame)&&(identical(other.total, total) || other.total == total)&&(identical(other.reason, reason) || other.reason == reason)&&(identical(other.hfr, hfr) || other.hfr == hfr)&&(identical(other.eccentricity, eccentricity) || other.eccentricity == eccentricity)&&(identical(other.starCount, starCount) || other.starCount == starCount)&&(identical(other.rejectPath, rejectPath) || other.rejectPath == rejectPath)&&(identical(other.consecutiveRejects, consecutiveRejects) || other.consecutiveRejects == consecutiveRejects)&&(identical(other.acceptedTotal, acceptedTotal) || other.acceptedTotal == acceptedTotal)&&(identical(other.rejectedTotal, rejectedTotal) || other.rejectedTotal == rejectedTotal)&&(identical(other.likelyCauseLabel, likelyCauseLabel) || other.likelyCauseLabel == likelyCauseLabel)&&const DeepCollectionEquality().equals(other._evidence, _evidence)&&(identical(other.skyBrightnessAtCapture, skyBrightnessAtCapture) || other.skyBrightnessAtCapture == skyBrightnessAtCapture)&&(identical(other.cloudCoverAtCapture, cloudCoverAtCapture) || other.cloudCoverAtCapture == cloudCoverAtCapture)&&(identical(other.windAtCapture, windAtCapture) || other.windAtCapture == windAtCapture)&&(identical(other.guideRmsAtCapture, guideRmsAtCapture) || other.guideRmsAtCapture == guideRmsAtCapture)&&(identical(other.sensorTempAtCapture, sensorTempAtCapture) || other.sensorTempAtCapture == sensorTempAtCapture)&&(identical(other.capture, capture) || other.capture == capture));
}


@override
int get hashCode => Object.hashAll([runtimeType,nodeId,frame,total,reason,hfr,eccentricity,starCount,rejectPath,consecutiveRejects,acceptedTotal,rejectedTotal,likelyCauseLabel,const DeepCollectionEquality().hash(_evidence),skyBrightnessAtCapture,cloudCoverAtCapture,windAtCapture,guideRmsAtCapture,sensorTempAtCapture,capture]);

@override
String toString() {
  return 'SequencerEvent.frameRejected(nodeId: $nodeId, frame: $frame, total: $total, reason: $reason, hfr: $hfr, eccentricity: $eccentricity, starCount: $starCount, rejectPath: $rejectPath, consecutiveRejects: $consecutiveRejects, acceptedTotal: $acceptedTotal, rejectedTotal: $rejectedTotal, likelyCauseLabel: $likelyCauseLabel, evidence: $evidence, skyBrightnessAtCapture: $skyBrightnessAtCapture, cloudCoverAtCapture: $cloudCoverAtCapture, windAtCapture: $windAtCapture, guideRmsAtCapture: $guideRmsAtCapture, sensorTempAtCapture: $sensorTempAtCapture, capture: $capture)';
}


}

/// @nodoc
abstract mixin class $SequencerEvent_FrameRejectedCopyWith<$Res> implements $SequencerEventCopyWith<$Res> {
  factory $SequencerEvent_FrameRejectedCopyWith(SequencerEvent_FrameRejected value, $Res Function(SequencerEvent_FrameRejected) _then) = _$SequencerEvent_FrameRejectedCopyWithImpl;
@useResult
$Res call({
 String nodeId, int frame, int total, String reason, double? hfr, double? eccentricity, int? starCount, String rejectPath, int consecutiveRejects, int acceptedTotal, int rejectedTotal, String? likelyCauseLabel, List<String> evidence, double? skyBrightnessAtCapture, double? cloudCoverAtCapture, double? windAtCapture, double? guideRmsAtCapture, double? sensorTempAtCapture, FrameCaptureMetadata capture
});




}
/// @nodoc
class _$SequencerEvent_FrameRejectedCopyWithImpl<$Res>
    implements $SequencerEvent_FrameRejectedCopyWith<$Res> {
  _$SequencerEvent_FrameRejectedCopyWithImpl(this._self, this._then);

  final SequencerEvent_FrameRejected _self;
  final $Res Function(SequencerEvent_FrameRejected) _then;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? nodeId = null,Object? frame = null,Object? total = null,Object? reason = null,Object? hfr = freezed,Object? eccentricity = freezed,Object? starCount = freezed,Object? rejectPath = null,Object? consecutiveRejects = null,Object? acceptedTotal = null,Object? rejectedTotal = null,Object? likelyCauseLabel = freezed,Object? evidence = null,Object? skyBrightnessAtCapture = freezed,Object? cloudCoverAtCapture = freezed,Object? windAtCapture = freezed,Object? guideRmsAtCapture = freezed,Object? sensorTempAtCapture = freezed,Object? capture = null,}) {
  return _then(SequencerEvent_FrameRejected(
nodeId: null == nodeId ? _self.nodeId : nodeId // ignore: cast_nullable_to_non_nullable
as String,frame: null == frame ? _self.frame : frame // ignore: cast_nullable_to_non_nullable
as int,total: null == total ? _self.total : total // ignore: cast_nullable_to_non_nullable
as int,reason: null == reason ? _self.reason : reason // ignore: cast_nullable_to_non_nullable
as String,hfr: freezed == hfr ? _self.hfr : hfr // ignore: cast_nullable_to_non_nullable
as double?,eccentricity: freezed == eccentricity ? _self.eccentricity : eccentricity // ignore: cast_nullable_to_non_nullable
as double?,starCount: freezed == starCount ? _self.starCount : starCount // ignore: cast_nullable_to_non_nullable
as int?,rejectPath: null == rejectPath ? _self.rejectPath : rejectPath // ignore: cast_nullable_to_non_nullable
as String,consecutiveRejects: null == consecutiveRejects ? _self.consecutiveRejects : consecutiveRejects // ignore: cast_nullable_to_non_nullable
as int,acceptedTotal: null == acceptedTotal ? _self.acceptedTotal : acceptedTotal // ignore: cast_nullable_to_non_nullable
as int,rejectedTotal: null == rejectedTotal ? _self.rejectedTotal : rejectedTotal // ignore: cast_nullable_to_non_nullable
as int,likelyCauseLabel: freezed == likelyCauseLabel ? _self.likelyCauseLabel : likelyCauseLabel // ignore: cast_nullable_to_non_nullable
as String?,evidence: null == evidence ? _self._evidence : evidence // ignore: cast_nullable_to_non_nullable
as List<String>,skyBrightnessAtCapture: freezed == skyBrightnessAtCapture ? _self.skyBrightnessAtCapture : skyBrightnessAtCapture // ignore: cast_nullable_to_non_nullable
as double?,cloudCoverAtCapture: freezed == cloudCoverAtCapture ? _self.cloudCoverAtCapture : cloudCoverAtCapture // ignore: cast_nullable_to_non_nullable
as double?,windAtCapture: freezed == windAtCapture ? _self.windAtCapture : windAtCapture // ignore: cast_nullable_to_non_nullable
as double?,guideRmsAtCapture: freezed == guideRmsAtCapture ? _self.guideRmsAtCapture : guideRmsAtCapture // ignore: cast_nullable_to_non_nullable
as double?,sensorTempAtCapture: freezed == sensorTempAtCapture ? _self.sensorTempAtCapture : sensorTempAtCapture // ignore: cast_nullable_to_non_nullable
as double?,capture: null == capture ? _self.capture : capture // ignore: cast_nullable_to_non_nullable
as FrameCaptureMetadata,
  ));
}


}

/// @nodoc


class SequencerEvent_SchedulerDecision extends SequencerEvent {
  const SequencerEvent_SchedulerDecision({required this.nodeId, required this.decisionCounter, this.pickedTargetId, this.pickedTargetName, this.pickedScore, required final  List<SchedulerScoreEntry> scores}): _scores = scores,super._();
  

 final  String nodeId;
/// 1-based decision counter for this scheduler instance.
 final  int decisionCounter;
/// `None` when no target cleared `min_score_to_run`.
 final  String? pickedTargetId;
 final  String? pickedTargetName;
/// Picked target's total score (0..=100). `None` when nothing
/// was picked.
 final  double? pickedScore;
/// Flat score table (runnable first, then by descending total).
 final  List<SchedulerScoreEntry> _scores;
/// Flat score table (runnable first, then by descending total).
 List<SchedulerScoreEntry> get scores {
  if (_scores is EqualUnmodifiableListView) return _scores;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_scores);
}


/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SequencerEvent_SchedulerDecisionCopyWith<SequencerEvent_SchedulerDecision> get copyWith => _$SequencerEvent_SchedulerDecisionCopyWithImpl<SequencerEvent_SchedulerDecision>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SequencerEvent_SchedulerDecision&&(identical(other.nodeId, nodeId) || other.nodeId == nodeId)&&(identical(other.decisionCounter, decisionCounter) || other.decisionCounter == decisionCounter)&&(identical(other.pickedTargetId, pickedTargetId) || other.pickedTargetId == pickedTargetId)&&(identical(other.pickedTargetName, pickedTargetName) || other.pickedTargetName == pickedTargetName)&&(identical(other.pickedScore, pickedScore) || other.pickedScore == pickedScore)&&const DeepCollectionEquality().equals(other._scores, _scores));
}


@override
int get hashCode => Object.hash(runtimeType,nodeId,decisionCounter,pickedTargetId,pickedTargetName,pickedScore,const DeepCollectionEquality().hash(_scores));

@override
String toString() {
  return 'SequencerEvent.schedulerDecision(nodeId: $nodeId, decisionCounter: $decisionCounter, pickedTargetId: $pickedTargetId, pickedTargetName: $pickedTargetName, pickedScore: $pickedScore, scores: $scores)';
}


}

/// @nodoc
abstract mixin class $SequencerEvent_SchedulerDecisionCopyWith<$Res> implements $SequencerEventCopyWith<$Res> {
  factory $SequencerEvent_SchedulerDecisionCopyWith(SequencerEvent_SchedulerDecision value, $Res Function(SequencerEvent_SchedulerDecision) _then) = _$SequencerEvent_SchedulerDecisionCopyWithImpl;
@useResult
$Res call({
 String nodeId, int decisionCounter, String? pickedTargetId, String? pickedTargetName, double? pickedScore, List<SchedulerScoreEntry> scores
});




}
/// @nodoc
class _$SequencerEvent_SchedulerDecisionCopyWithImpl<$Res>
    implements $SequencerEvent_SchedulerDecisionCopyWith<$Res> {
  _$SequencerEvent_SchedulerDecisionCopyWithImpl(this._self, this._then);

  final SequencerEvent_SchedulerDecision _self;
  final $Res Function(SequencerEvent_SchedulerDecision) _then;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? nodeId = null,Object? decisionCounter = null,Object? pickedTargetId = freezed,Object? pickedTargetName = freezed,Object? pickedScore = freezed,Object? scores = null,}) {
  return _then(SequencerEvent_SchedulerDecision(
nodeId: null == nodeId ? _self.nodeId : nodeId // ignore: cast_nullable_to_non_nullable
as String,decisionCounter: null == decisionCounter ? _self.decisionCounter : decisionCounter // ignore: cast_nullable_to_non_nullable
as int,pickedTargetId: freezed == pickedTargetId ? _self.pickedTargetId : pickedTargetId // ignore: cast_nullable_to_non_nullable
as String?,pickedTargetName: freezed == pickedTargetName ? _self.pickedTargetName : pickedTargetName // ignore: cast_nullable_to_non_nullable
as String?,pickedScore: freezed == pickedScore ? _self.pickedScore : pickedScore // ignore: cast_nullable_to_non_nullable
as double?,scores: null == scores ? _self._scores : scores // ignore: cast_nullable_to_non_nullable
as List<SchedulerScoreEntry>,
  ));
}


}

/// @nodoc


class SequencerEvent_IntegrationBudget extends SequencerEvent {
  const SequencerEvent_IntegrationBudget({required this.targetId, required this.filter, required this.completedSecs, required this.budgetSecs, required this.fraction, required this.budgetMet}): super._();
  

/// The TargetHeader node id this budget belongs to.
 final  String targetId;
/// Filter the credit was applied to (`""` for no-filter cameras).
 final  String filter;
 final  double completedSecs;
 final  double budgetSecs;
 final  double fraction;
 final  bool budgetMet;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SequencerEvent_IntegrationBudgetCopyWith<SequencerEvent_IntegrationBudget> get copyWith => _$SequencerEvent_IntegrationBudgetCopyWithImpl<SequencerEvent_IntegrationBudget>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SequencerEvent_IntegrationBudget&&(identical(other.targetId, targetId) || other.targetId == targetId)&&(identical(other.filter, filter) || other.filter == filter)&&(identical(other.completedSecs, completedSecs) || other.completedSecs == completedSecs)&&(identical(other.budgetSecs, budgetSecs) || other.budgetSecs == budgetSecs)&&(identical(other.fraction, fraction) || other.fraction == fraction)&&(identical(other.budgetMet, budgetMet) || other.budgetMet == budgetMet));
}


@override
int get hashCode => Object.hash(runtimeType,targetId,filter,completedSecs,budgetSecs,fraction,budgetMet);

@override
String toString() {
  return 'SequencerEvent.integrationBudget(targetId: $targetId, filter: $filter, completedSecs: $completedSecs, budgetSecs: $budgetSecs, fraction: $fraction, budgetMet: $budgetMet)';
}


}

/// @nodoc
abstract mixin class $SequencerEvent_IntegrationBudgetCopyWith<$Res> implements $SequencerEventCopyWith<$Res> {
  factory $SequencerEvent_IntegrationBudgetCopyWith(SequencerEvent_IntegrationBudget value, $Res Function(SequencerEvent_IntegrationBudget) _then) = _$SequencerEvent_IntegrationBudgetCopyWithImpl;
@useResult
$Res call({
 String targetId, String filter, double completedSecs, double budgetSecs, double fraction, bool budgetMet
});




}
/// @nodoc
class _$SequencerEvent_IntegrationBudgetCopyWithImpl<$Res>
    implements $SequencerEvent_IntegrationBudgetCopyWith<$Res> {
  _$SequencerEvent_IntegrationBudgetCopyWithImpl(this._self, this._then);

  final SequencerEvent_IntegrationBudget _self;
  final $Res Function(SequencerEvent_IntegrationBudget) _then;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? targetId = null,Object? filter = null,Object? completedSecs = null,Object? budgetSecs = null,Object? fraction = null,Object? budgetMet = null,}) {
  return _then(SequencerEvent_IntegrationBudget(
targetId: null == targetId ? _self.targetId : targetId // ignore: cast_nullable_to_non_nullable
as String,filter: null == filter ? _self.filter : filter // ignore: cast_nullable_to_non_nullable
as String,completedSecs: null == completedSecs ? _self.completedSecs : completedSecs // ignore: cast_nullable_to_non_nullable
as double,budgetSecs: null == budgetSecs ? _self.budgetSecs : budgetSecs // ignore: cast_nullable_to_non_nullable
as double,fraction: null == fraction ? _self.fraction : fraction // ignore: cast_nullable_to_non_nullable
as double,budgetMet: null == budgetMet ? _self.budgetMet : budgetMet // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

/// @nodoc


class SequencerEvent_ExposureAdjusted extends SequencerEvent {
  const SequencerEvent_ExposureAdjusted({required this.nodeId, required this.adaptedSecs, required this.nominalSecs, this.skyBrightnessMag, this.filter, required this.reason, required this.unchanged}): super._();
  

 final  String nodeId;
/// Adapted (effective) exposure duration in seconds.
 final  double adaptedSecs;
/// User-configured nominal duration in seconds.
 final  double nominalSecs;
/// Live sky brightness used in the decision (mag/arcsec²). `None`
/// when the adapter fell back due to missing telemetry.
 final  double? skyBrightnessMag;
/// Filter being captured through. `None` for monochrome / no
/// filter wheel rigs.
 final  String? filter;
/// The reason's wire word, as
/// `test_fixtures/wire_words/adaptive_exposure_reasons.json` lists them.
 final  String reason;
/// The burst is taken at its planned length.
 final  bool unchanged;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SequencerEvent_ExposureAdjustedCopyWith<SequencerEvent_ExposureAdjusted> get copyWith => _$SequencerEvent_ExposureAdjustedCopyWithImpl<SequencerEvent_ExposureAdjusted>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SequencerEvent_ExposureAdjusted&&(identical(other.nodeId, nodeId) || other.nodeId == nodeId)&&(identical(other.adaptedSecs, adaptedSecs) || other.adaptedSecs == adaptedSecs)&&(identical(other.nominalSecs, nominalSecs) || other.nominalSecs == nominalSecs)&&(identical(other.skyBrightnessMag, skyBrightnessMag) || other.skyBrightnessMag == skyBrightnessMag)&&(identical(other.filter, filter) || other.filter == filter)&&(identical(other.reason, reason) || other.reason == reason)&&(identical(other.unchanged, unchanged) || other.unchanged == unchanged));
}


@override
int get hashCode => Object.hash(runtimeType,nodeId,adaptedSecs,nominalSecs,skyBrightnessMag,filter,reason,unchanged);

@override
String toString() {
  return 'SequencerEvent.exposureAdjusted(nodeId: $nodeId, adaptedSecs: $adaptedSecs, nominalSecs: $nominalSecs, skyBrightnessMag: $skyBrightnessMag, filter: $filter, reason: $reason, unchanged: $unchanged)';
}


}

/// @nodoc
abstract mixin class $SequencerEvent_ExposureAdjustedCopyWith<$Res> implements $SequencerEventCopyWith<$Res> {
  factory $SequencerEvent_ExposureAdjustedCopyWith(SequencerEvent_ExposureAdjusted value, $Res Function(SequencerEvent_ExposureAdjusted) _then) = _$SequencerEvent_ExposureAdjustedCopyWithImpl;
@useResult
$Res call({
 String nodeId, double adaptedSecs, double nominalSecs, double? skyBrightnessMag, String? filter, String reason, bool unchanged
});




}
/// @nodoc
class _$SequencerEvent_ExposureAdjustedCopyWithImpl<$Res>
    implements $SequencerEvent_ExposureAdjustedCopyWith<$Res> {
  _$SequencerEvent_ExposureAdjustedCopyWithImpl(this._self, this._then);

  final SequencerEvent_ExposureAdjusted _self;
  final $Res Function(SequencerEvent_ExposureAdjusted) _then;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? nodeId = null,Object? adaptedSecs = null,Object? nominalSecs = null,Object? skyBrightnessMag = freezed,Object? filter = freezed,Object? reason = null,Object? unchanged = null,}) {
  return _then(SequencerEvent_ExposureAdjusted(
nodeId: null == nodeId ? _self.nodeId : nodeId // ignore: cast_nullable_to_non_nullable
as String,adaptedSecs: null == adaptedSecs ? _self.adaptedSecs : adaptedSecs // ignore: cast_nullable_to_non_nullable
as double,nominalSecs: null == nominalSecs ? _self.nominalSecs : nominalSecs // ignore: cast_nullable_to_non_nullable
as double,skyBrightnessMag: freezed == skyBrightnessMag ? _self.skyBrightnessMag : skyBrightnessMag // ignore: cast_nullable_to_non_nullable
as double?,filter: freezed == filter ? _self.filter : filter // ignore: cast_nullable_to_non_nullable
as String?,reason: null == reason ? _self.reason : reason // ignore: cast_nullable_to_non_nullable
as String,unchanged: null == unchanged ? _self.unchanged : unchanged // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

/// @nodoc


class SequencerEvent_PhotometryFrame extends SequencerEvent {
  const SequencerEvent_PhotometryFrame({required this.nodeId, required this.targetDesignation, required final  List<String> referenceStars, required this.frame, required this.total, required this.filter, required this.exposureSecs, this.airmass, this.fwhmArcsec, this.snr, required this.mjdObs, required this.frameStartUnix, required this.accepted, this.rejectReason, required this.reduceLive, required this.applyDifferential}): _referenceStars = referenceStars,super._();
  

/// Node ID for mapping progress to the correct tree node.
 final  String nodeId;
/// Resolved target designation (e.g. `"V* DY Peg"`).
 final  String targetDesignation;
/// Reference / comparison star designations used for differential
/// photometry. Empty when differential photometry is disabled.
 final  List<String> _referenceStars;
/// Reference / comparison star designations used for differential
/// photometry. Empty when differential photometry is disabled.
 List<String> get referenceStars {
  if (_referenceStars is EqualUnmodifiableListView) return _referenceStars;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_referenceStars);
}

/// 1-based frame index within the current photometry burst.
 final  int frame;
 final  int total;
 final  String filter;
 final  double exposureSecs;
/// Airmass at exposure midpoint. `None` when no WCS / pointing was
/// available to compute it.
 final  double? airmass;
/// Measured stellar FWHM (arc-seconds). `None` when the frame yielded
/// no usable star measurement.
 final  double? fwhmArcsec;
/// Signal-to-noise ratio of the target aperture. `None` when not
/// measured.
 final  double? snr;
/// Modified Julian Date at exposure midpoint (FITS `MJD-OBS`).
 final  double mjdObs;
/// Unix epoch seconds at exposure start.
 final  double frameStartUnix;
/// True when the frame passed every quality gate
/// (`PhotometryFrameVerdict::Pass`).
 final  bool accepted;
/// Rejection reason when `accepted == false`
/// (`PhotometryFrameVerdict::Reject { reason }`); `None` when accepted.
 final  String? rejectReason;
/// True when live reduction was performed for this frame.
 final  bool reduceLive;
/// True when differential photometry was applied for this frame.
 final  bool applyDifferential;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SequencerEvent_PhotometryFrameCopyWith<SequencerEvent_PhotometryFrame> get copyWith => _$SequencerEvent_PhotometryFrameCopyWithImpl<SequencerEvent_PhotometryFrame>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SequencerEvent_PhotometryFrame&&(identical(other.nodeId, nodeId) || other.nodeId == nodeId)&&(identical(other.targetDesignation, targetDesignation) || other.targetDesignation == targetDesignation)&&const DeepCollectionEquality().equals(other._referenceStars, _referenceStars)&&(identical(other.frame, frame) || other.frame == frame)&&(identical(other.total, total) || other.total == total)&&(identical(other.filter, filter) || other.filter == filter)&&(identical(other.exposureSecs, exposureSecs) || other.exposureSecs == exposureSecs)&&(identical(other.airmass, airmass) || other.airmass == airmass)&&(identical(other.fwhmArcsec, fwhmArcsec) || other.fwhmArcsec == fwhmArcsec)&&(identical(other.snr, snr) || other.snr == snr)&&(identical(other.mjdObs, mjdObs) || other.mjdObs == mjdObs)&&(identical(other.frameStartUnix, frameStartUnix) || other.frameStartUnix == frameStartUnix)&&(identical(other.accepted, accepted) || other.accepted == accepted)&&(identical(other.rejectReason, rejectReason) || other.rejectReason == rejectReason)&&(identical(other.reduceLive, reduceLive) || other.reduceLive == reduceLive)&&(identical(other.applyDifferential, applyDifferential) || other.applyDifferential == applyDifferential));
}


@override
int get hashCode => Object.hash(runtimeType,nodeId,targetDesignation,const DeepCollectionEquality().hash(_referenceStars),frame,total,filter,exposureSecs,airmass,fwhmArcsec,snr,mjdObs,frameStartUnix,accepted,rejectReason,reduceLive,applyDifferential);

@override
String toString() {
  return 'SequencerEvent.photometryFrame(nodeId: $nodeId, targetDesignation: $targetDesignation, referenceStars: $referenceStars, frame: $frame, total: $total, filter: $filter, exposureSecs: $exposureSecs, airmass: $airmass, fwhmArcsec: $fwhmArcsec, snr: $snr, mjdObs: $mjdObs, frameStartUnix: $frameStartUnix, accepted: $accepted, rejectReason: $rejectReason, reduceLive: $reduceLive, applyDifferential: $applyDifferential)';
}


}

/// @nodoc
abstract mixin class $SequencerEvent_PhotometryFrameCopyWith<$Res> implements $SequencerEventCopyWith<$Res> {
  factory $SequencerEvent_PhotometryFrameCopyWith(SequencerEvent_PhotometryFrame value, $Res Function(SequencerEvent_PhotometryFrame) _then) = _$SequencerEvent_PhotometryFrameCopyWithImpl;
@useResult
$Res call({
 String nodeId, String targetDesignation, List<String> referenceStars, int frame, int total, String filter, double exposureSecs, double? airmass, double? fwhmArcsec, double? snr, double mjdObs, double frameStartUnix, bool accepted, String? rejectReason, bool reduceLive, bool applyDifferential
});




}
/// @nodoc
class _$SequencerEvent_PhotometryFrameCopyWithImpl<$Res>
    implements $SequencerEvent_PhotometryFrameCopyWith<$Res> {
  _$SequencerEvent_PhotometryFrameCopyWithImpl(this._self, this._then);

  final SequencerEvent_PhotometryFrame _self;
  final $Res Function(SequencerEvent_PhotometryFrame) _then;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? nodeId = null,Object? targetDesignation = null,Object? referenceStars = null,Object? frame = null,Object? total = null,Object? filter = null,Object? exposureSecs = null,Object? airmass = freezed,Object? fwhmArcsec = freezed,Object? snr = freezed,Object? mjdObs = null,Object? frameStartUnix = null,Object? accepted = null,Object? rejectReason = freezed,Object? reduceLive = null,Object? applyDifferential = null,}) {
  return _then(SequencerEvent_PhotometryFrame(
nodeId: null == nodeId ? _self.nodeId : nodeId // ignore: cast_nullable_to_non_nullable
as String,targetDesignation: null == targetDesignation ? _self.targetDesignation : targetDesignation // ignore: cast_nullable_to_non_nullable
as String,referenceStars: null == referenceStars ? _self._referenceStars : referenceStars // ignore: cast_nullable_to_non_nullable
as List<String>,frame: null == frame ? _self.frame : frame // ignore: cast_nullable_to_non_nullable
as int,total: null == total ? _self.total : total // ignore: cast_nullable_to_non_nullable
as int,filter: null == filter ? _self.filter : filter // ignore: cast_nullable_to_non_nullable
as String,exposureSecs: null == exposureSecs ? _self.exposureSecs : exposureSecs // ignore: cast_nullable_to_non_nullable
as double,airmass: freezed == airmass ? _self.airmass : airmass // ignore: cast_nullable_to_non_nullable
as double?,fwhmArcsec: freezed == fwhmArcsec ? _self.fwhmArcsec : fwhmArcsec // ignore: cast_nullable_to_non_nullable
as double?,snr: freezed == snr ? _self.snr : snr // ignore: cast_nullable_to_non_nullable
as double?,mjdObs: null == mjdObs ? _self.mjdObs : mjdObs // ignore: cast_nullable_to_non_nullable
as double,frameStartUnix: null == frameStartUnix ? _self.frameStartUnix : frameStartUnix // ignore: cast_nullable_to_non_nullable
as double,accepted: null == accepted ? _self.accepted : accepted // ignore: cast_nullable_to_non_nullable
as bool,rejectReason: freezed == rejectReason ? _self.rejectReason : rejectReason // ignore: cast_nullable_to_non_nullable
as String?,reduceLive: null == reduceLive ? _self.reduceLive : reduceLive // ignore: cast_nullable_to_non_nullable
as bool,applyDifferential: null == applyDifferential ? _self.applyDifferential : applyDifferential // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

/// @nodoc


class SequencerEvent_PhotometryCadenceBroken extends SequencerEvent {
  const SequencerEvent_PhotometryCadenceBroken({required this.nodeId, required this.frame, required this.total, required this.gapSecs, required this.maxGapSecs, required this.cadenceBreaks}): super._();
  

/// Node ID for mapping progress to the correct tree node.
 final  String nodeId;
/// 1-based frame index whose start broke the cadence.
 final  int frame;
 final  int total;
/// Observed start-to-start gap (seconds).
 final  double gapSecs;
/// Configured maximum allowed gap (seconds).
 final  double maxGapSecs;
/// Cumulative cadence breaks for the current node run.
 final  int cadenceBreaks;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SequencerEvent_PhotometryCadenceBrokenCopyWith<SequencerEvent_PhotometryCadenceBroken> get copyWith => _$SequencerEvent_PhotometryCadenceBrokenCopyWithImpl<SequencerEvent_PhotometryCadenceBroken>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SequencerEvent_PhotometryCadenceBroken&&(identical(other.nodeId, nodeId) || other.nodeId == nodeId)&&(identical(other.frame, frame) || other.frame == frame)&&(identical(other.total, total) || other.total == total)&&(identical(other.gapSecs, gapSecs) || other.gapSecs == gapSecs)&&(identical(other.maxGapSecs, maxGapSecs) || other.maxGapSecs == maxGapSecs)&&(identical(other.cadenceBreaks, cadenceBreaks) || other.cadenceBreaks == cadenceBreaks));
}


@override
int get hashCode => Object.hash(runtimeType,nodeId,frame,total,gapSecs,maxGapSecs,cadenceBreaks);

@override
String toString() {
  return 'SequencerEvent.photometryCadenceBroken(nodeId: $nodeId, frame: $frame, total: $total, gapSecs: $gapSecs, maxGapSecs: $maxGapSecs, cadenceBreaks: $cadenceBreaks)';
}


}

/// @nodoc
abstract mixin class $SequencerEvent_PhotometryCadenceBrokenCopyWith<$Res> implements $SequencerEventCopyWith<$Res> {
  factory $SequencerEvent_PhotometryCadenceBrokenCopyWith(SequencerEvent_PhotometryCadenceBroken value, $Res Function(SequencerEvent_PhotometryCadenceBroken) _then) = _$SequencerEvent_PhotometryCadenceBrokenCopyWithImpl;
@useResult
$Res call({
 String nodeId, int frame, int total, double gapSecs, double maxGapSecs, int cadenceBreaks
});




}
/// @nodoc
class _$SequencerEvent_PhotometryCadenceBrokenCopyWithImpl<$Res>
    implements $SequencerEvent_PhotometryCadenceBrokenCopyWith<$Res> {
  _$SequencerEvent_PhotometryCadenceBrokenCopyWithImpl(this._self, this._then);

  final SequencerEvent_PhotometryCadenceBroken _self;
  final $Res Function(SequencerEvent_PhotometryCadenceBroken) _then;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? nodeId = null,Object? frame = null,Object? total = null,Object? gapSecs = null,Object? maxGapSecs = null,Object? cadenceBreaks = null,}) {
  return _then(SequencerEvent_PhotometryCadenceBroken(
nodeId: null == nodeId ? _self.nodeId : nodeId // ignore: cast_nullable_to_non_nullable
as String,frame: null == frame ? _self.frame : frame // ignore: cast_nullable_to_non_nullable
as int,total: null == total ? _self.total : total // ignore: cast_nullable_to_non_nullable
as int,gapSecs: null == gapSecs ? _self.gapSecs : gapSecs // ignore: cast_nullable_to_non_nullable
as double,maxGapSecs: null == maxGapSecs ? _self.maxGapSecs : maxGapSecs // ignore: cast_nullable_to_non_nullable
as double,cadenceBreaks: null == cadenceBreaks ? _self.cadenceBreaks : cadenceBreaks // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class SequencerEvent_PhotometrySummary extends SequencerEvent {
  const SequencerEvent_PhotometrySummary({required this.nodeId, required this.targetDesignation, required this.filter, required this.framesCaptured, required this.cadenceBreaks, this.lastRejectReason}): super._();
  

/// Node ID for mapping progress to the correct tree node.
 final  String nodeId;
 final  String targetDesignation;
 final  String filter;
/// Number of frames captured during the burst (accepted + rejected).
 final  int framesCaptured;
/// Total cadence breaks observed during the burst.
 final  int cadenceBreaks;
/// Last rejection reason seen during the burst; `None` when no frame
/// was rejected.
 final  String? lastRejectReason;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SequencerEvent_PhotometrySummaryCopyWith<SequencerEvent_PhotometrySummary> get copyWith => _$SequencerEvent_PhotometrySummaryCopyWithImpl<SequencerEvent_PhotometrySummary>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SequencerEvent_PhotometrySummary&&(identical(other.nodeId, nodeId) || other.nodeId == nodeId)&&(identical(other.targetDesignation, targetDesignation) || other.targetDesignation == targetDesignation)&&(identical(other.filter, filter) || other.filter == filter)&&(identical(other.framesCaptured, framesCaptured) || other.framesCaptured == framesCaptured)&&(identical(other.cadenceBreaks, cadenceBreaks) || other.cadenceBreaks == cadenceBreaks)&&(identical(other.lastRejectReason, lastRejectReason) || other.lastRejectReason == lastRejectReason));
}


@override
int get hashCode => Object.hash(runtimeType,nodeId,targetDesignation,filter,framesCaptured,cadenceBreaks,lastRejectReason);

@override
String toString() {
  return 'SequencerEvent.photometrySummary(nodeId: $nodeId, targetDesignation: $targetDesignation, filter: $filter, framesCaptured: $framesCaptured, cadenceBreaks: $cadenceBreaks, lastRejectReason: $lastRejectReason)';
}


}

/// @nodoc
abstract mixin class $SequencerEvent_PhotometrySummaryCopyWith<$Res> implements $SequencerEventCopyWith<$Res> {
  factory $SequencerEvent_PhotometrySummaryCopyWith(SequencerEvent_PhotometrySummary value, $Res Function(SequencerEvent_PhotometrySummary) _then) = _$SequencerEvent_PhotometrySummaryCopyWithImpl;
@useResult
$Res call({
 String nodeId, String targetDesignation, String filter, int framesCaptured, int cadenceBreaks, String? lastRejectReason
});




}
/// @nodoc
class _$SequencerEvent_PhotometrySummaryCopyWithImpl<$Res>
    implements $SequencerEvent_PhotometrySummaryCopyWith<$Res> {
  _$SequencerEvent_PhotometrySummaryCopyWithImpl(this._self, this._then);

  final SequencerEvent_PhotometrySummary _self;
  final $Res Function(SequencerEvent_PhotometrySummary) _then;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? nodeId = null,Object? targetDesignation = null,Object? filter = null,Object? framesCaptured = null,Object? cadenceBreaks = null,Object? lastRejectReason = freezed,}) {
  return _then(SequencerEvent_PhotometrySummary(
nodeId: null == nodeId ? _self.nodeId : nodeId // ignore: cast_nullable_to_non_nullable
as String,targetDesignation: null == targetDesignation ? _self.targetDesignation : targetDesignation // ignore: cast_nullable_to_non_nullable
as String,filter: null == filter ? _self.filter : filter // ignore: cast_nullable_to_non_nullable
as String,framesCaptured: null == framesCaptured ? _self.framesCaptured : framesCaptured // ignore: cast_nullable_to_non_nullable
as int,cadenceBreaks: null == cadenceBreaks ? _self.cadenceBreaks : cadenceBreaks // ignore: cast_nullable_to_non_nullable
as int,lastRejectReason: freezed == lastRejectReason ? _self.lastRejectReason : lastRejectReason // ignore: cast_nullable_to_non_nullable
as String?,
  ));
}


}

/// @nodoc


class SequencerEvent_Recovery extends SequencerEvent {
  const SequencerEvent_Recovery({required this.stage, required this.snapshot}): super._();
  

 final  RecoveryStage stage;
 final  RecoverySnapshot snapshot;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SequencerEvent_RecoveryCopyWith<SequencerEvent_Recovery> get copyWith => _$SequencerEvent_RecoveryCopyWithImpl<SequencerEvent_Recovery>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SequencerEvent_Recovery&&(identical(other.stage, stage) || other.stage == stage)&&(identical(other.snapshot, snapshot) || other.snapshot == snapshot));
}


@override
int get hashCode => Object.hash(runtimeType,stage,snapshot);

@override
String toString() {
  return 'SequencerEvent.recovery(stage: $stage, snapshot: $snapshot)';
}


}

/// @nodoc
abstract mixin class $SequencerEvent_RecoveryCopyWith<$Res> implements $SequencerEventCopyWith<$Res> {
  factory $SequencerEvent_RecoveryCopyWith(SequencerEvent_Recovery value, $Res Function(SequencerEvent_Recovery) _then) = _$SequencerEvent_RecoveryCopyWithImpl;
@useResult
$Res call({
 RecoveryStage stage, RecoverySnapshot snapshot
});


$RecoveryStageCopyWith<$Res> get stage;

}
/// @nodoc
class _$SequencerEvent_RecoveryCopyWithImpl<$Res>
    implements $SequencerEvent_RecoveryCopyWith<$Res> {
  _$SequencerEvent_RecoveryCopyWithImpl(this._self, this._then);

  final SequencerEvent_Recovery _self;
  final $Res Function(SequencerEvent_Recovery) _then;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? stage = null,Object? snapshot = null,}) {
  return _then(SequencerEvent_Recovery(
stage: null == stage ? _self.stage : stage // ignore: cast_nullable_to_non_nullable
as RecoveryStage,snapshot: null == snapshot ? _self.snapshot : snapshot // ignore: cast_nullable_to_non_nullable
as RecoverySnapshot,
  ));
}

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@override
@pragma('vm:prefer-inline')
$RecoveryStageCopyWith<$Res> get stage {
  
  return $RecoveryStageCopyWith<$Res>(_self.stage, (value) {
    return _then(_self.copyWith(stage: value));
  });
}
}

/// @nodoc


class SequencerEvent_PluginNodeRequested extends SequencerEvent {
  const SequencerEvent_PluginNodeRequested({required this.nodeId, required this.requestId, required this.pluginId, required this.nodeTypeId, required this.configJson, this.displayName, required this.timeoutSecs}): super._();
  

/// Executor-side node identifier. The reply MUST echo this.
 final  String nodeId;
/// Names this visit of the node. The reply MUST echo this.
 final  String requestId;
/// Stable plugin identifier (e.g. `com.example.pushover`).
 final  String pluginId;
/// Stable per-plugin node type identifier (e.g. `pushover.notify`).
 final  String nodeTypeId;
/// Opaque JSON payload the plugin author authored on the Dart
/// side. Rust forwards verbatim.
 final  String configJson;
/// Optional human-readable label. `None` => UI uses
/// `node_type_id`.
 final  String? displayName;
/// Effective timeout (seconds) the Rust side will wait. Dart
/// MUST honor this; a longer run on the Dart side will be
/// timed out by Rust first and surfaced as a failure.
 final  int timeoutSecs;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SequencerEvent_PluginNodeRequestedCopyWith<SequencerEvent_PluginNodeRequested> get copyWith => _$SequencerEvent_PluginNodeRequestedCopyWithImpl<SequencerEvent_PluginNodeRequested>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SequencerEvent_PluginNodeRequested&&(identical(other.nodeId, nodeId) || other.nodeId == nodeId)&&(identical(other.requestId, requestId) || other.requestId == requestId)&&(identical(other.pluginId, pluginId) || other.pluginId == pluginId)&&(identical(other.nodeTypeId, nodeTypeId) || other.nodeTypeId == nodeTypeId)&&(identical(other.configJson, configJson) || other.configJson == configJson)&&(identical(other.displayName, displayName) || other.displayName == displayName)&&(identical(other.timeoutSecs, timeoutSecs) || other.timeoutSecs == timeoutSecs));
}


@override
int get hashCode => Object.hash(runtimeType,nodeId,requestId,pluginId,nodeTypeId,configJson,displayName,timeoutSecs);

@override
String toString() {
  return 'SequencerEvent.pluginNodeRequested(nodeId: $nodeId, requestId: $requestId, pluginId: $pluginId, nodeTypeId: $nodeTypeId, configJson: $configJson, displayName: $displayName, timeoutSecs: $timeoutSecs)';
}


}

/// @nodoc
abstract mixin class $SequencerEvent_PluginNodeRequestedCopyWith<$Res> implements $SequencerEventCopyWith<$Res> {
  factory $SequencerEvent_PluginNodeRequestedCopyWith(SequencerEvent_PluginNodeRequested value, $Res Function(SequencerEvent_PluginNodeRequested) _then) = _$SequencerEvent_PluginNodeRequestedCopyWithImpl;
@useResult
$Res call({
 String nodeId, String requestId, String pluginId, String nodeTypeId, String configJson, String? displayName, int timeoutSecs
});




}
/// @nodoc
class _$SequencerEvent_PluginNodeRequestedCopyWithImpl<$Res>
    implements $SequencerEvent_PluginNodeRequestedCopyWith<$Res> {
  _$SequencerEvent_PluginNodeRequestedCopyWithImpl(this._self, this._then);

  final SequencerEvent_PluginNodeRequested _self;
  final $Res Function(SequencerEvent_PluginNodeRequested) _then;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? nodeId = null,Object? requestId = null,Object? pluginId = null,Object? nodeTypeId = null,Object? configJson = null,Object? displayName = freezed,Object? timeoutSecs = null,}) {
  return _then(SequencerEvent_PluginNodeRequested(
nodeId: null == nodeId ? _self.nodeId : nodeId // ignore: cast_nullable_to_non_nullable
as String,requestId: null == requestId ? _self.requestId : requestId // ignore: cast_nullable_to_non_nullable
as String,pluginId: null == pluginId ? _self.pluginId : pluginId // ignore: cast_nullable_to_non_nullable
as String,nodeTypeId: null == nodeTypeId ? _self.nodeTypeId : nodeTypeId // ignore: cast_nullable_to_non_nullable
as String,configJson: null == configJson ? _self.configJson : configJson // ignore: cast_nullable_to_non_nullable
as String,displayName: freezed == displayName ? _self.displayName : displayName // ignore: cast_nullable_to_non_nullable
as String?,timeoutSecs: null == timeoutSecs ? _self.timeoutSecs : timeoutSecs // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class SequencerEvent_PluginNodeProgress extends SequencerEvent {
  const SequencerEvent_PluginNodeProgress({required this.nodeId, required this.pluginId, required this.nodeTypeId, required this.detailJson}): super._();
  

 final  String nodeId;
 final  String pluginId;
 final  String nodeTypeId;
/// Stringified plugin-authored payload. Empty string when the
/// plugin emitted no payload.
 final  String detailJson;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SequencerEvent_PluginNodeProgressCopyWith<SequencerEvent_PluginNodeProgress> get copyWith => _$SequencerEvent_PluginNodeProgressCopyWithImpl<SequencerEvent_PluginNodeProgress>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SequencerEvent_PluginNodeProgress&&(identical(other.nodeId, nodeId) || other.nodeId == nodeId)&&(identical(other.pluginId, pluginId) || other.pluginId == pluginId)&&(identical(other.nodeTypeId, nodeTypeId) || other.nodeTypeId == nodeTypeId)&&(identical(other.detailJson, detailJson) || other.detailJson == detailJson));
}


@override
int get hashCode => Object.hash(runtimeType,nodeId,pluginId,nodeTypeId,detailJson);

@override
String toString() {
  return 'SequencerEvent.pluginNodeProgress(nodeId: $nodeId, pluginId: $pluginId, nodeTypeId: $nodeTypeId, detailJson: $detailJson)';
}


}

/// @nodoc
abstract mixin class $SequencerEvent_PluginNodeProgressCopyWith<$Res> implements $SequencerEventCopyWith<$Res> {
  factory $SequencerEvent_PluginNodeProgressCopyWith(SequencerEvent_PluginNodeProgress value, $Res Function(SequencerEvent_PluginNodeProgress) _then) = _$SequencerEvent_PluginNodeProgressCopyWithImpl;
@useResult
$Res call({
 String nodeId, String pluginId, String nodeTypeId, String detailJson
});




}
/// @nodoc
class _$SequencerEvent_PluginNodeProgressCopyWithImpl<$Res>
    implements $SequencerEvent_PluginNodeProgressCopyWith<$Res> {
  _$SequencerEvent_PluginNodeProgressCopyWithImpl(this._self, this._then);

  final SequencerEvent_PluginNodeProgress _self;
  final $Res Function(SequencerEvent_PluginNodeProgress) _then;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? nodeId = null,Object? pluginId = null,Object? nodeTypeId = null,Object? detailJson = null,}) {
  return _then(SequencerEvent_PluginNodeProgress(
nodeId: null == nodeId ? _self.nodeId : nodeId // ignore: cast_nullable_to_non_nullable
as String,pluginId: null == pluginId ? _self.pluginId : pluginId // ignore: cast_nullable_to_non_nullable
as String,nodeTypeId: null == nodeTypeId ? _self.nodeTypeId : nodeTypeId // ignore: cast_nullable_to_non_nullable
as String,detailJson: null == detailJson ? _self.detailJson : detailJson // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class SequencerEvent_DecisionLogged extends SequencerEvent {
  const SequencerEvent_DecisionLogged({required this.timestampIso, required this.category, required this.summary, required this.detailsJson, this.nodeId, this.sequenceRunId, this.notice, this.stop}): super._();
  

/// ISO-8601 UTC timestamp when the decision was made.
 final  String timestampIso;
/// Stable wire key for the underlying DecisionCategory variant.
 final  String category;
/// One-line human-readable summary.
 final  String summary;
/// JSON-stringified opaque details payload.
 final  String detailsJson;
/// Optional associated node id (scheduler / target / exposure
/// node).
 final  String? nodeId;
/// `sequence_runs.id` this decision belongs to, if the executor
/// has been stamped with one.
 final  PlatformInt64? sequenceRunId;
/// Set on the row of a happening the operator is told about once.
 final  SequencerNotice? notice;
/// Set on the rows that record a run's stop.
 final  SequencerStop? stop;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SequencerEvent_DecisionLoggedCopyWith<SequencerEvent_DecisionLogged> get copyWith => _$SequencerEvent_DecisionLoggedCopyWithImpl<SequencerEvent_DecisionLogged>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SequencerEvent_DecisionLogged&&(identical(other.timestampIso, timestampIso) || other.timestampIso == timestampIso)&&(identical(other.category, category) || other.category == category)&&(identical(other.summary, summary) || other.summary == summary)&&(identical(other.detailsJson, detailsJson) || other.detailsJson == detailsJson)&&(identical(other.nodeId, nodeId) || other.nodeId == nodeId)&&(identical(other.sequenceRunId, sequenceRunId) || other.sequenceRunId == sequenceRunId)&&(identical(other.notice, notice) || other.notice == notice)&&(identical(other.stop, stop) || other.stop == stop));
}


@override
int get hashCode => Object.hash(runtimeType,timestampIso,category,summary,detailsJson,nodeId,sequenceRunId,notice,stop);

@override
String toString() {
  return 'SequencerEvent.decisionLogged(timestampIso: $timestampIso, category: $category, summary: $summary, detailsJson: $detailsJson, nodeId: $nodeId, sequenceRunId: $sequenceRunId, notice: $notice, stop: $stop)';
}


}

/// @nodoc
abstract mixin class $SequencerEvent_DecisionLoggedCopyWith<$Res> implements $SequencerEventCopyWith<$Res> {
  factory $SequencerEvent_DecisionLoggedCopyWith(SequencerEvent_DecisionLogged value, $Res Function(SequencerEvent_DecisionLogged) _then) = _$SequencerEvent_DecisionLoggedCopyWithImpl;
@useResult
$Res call({
 String timestampIso, String category, String summary, String detailsJson, String? nodeId, PlatformInt64? sequenceRunId, SequencerNotice? notice, SequencerStop? stop
});


$SequencerNoticeCopyWith<$Res>? get notice;$SequencerStopCopyWith<$Res>? get stop;

}
/// @nodoc
class _$SequencerEvent_DecisionLoggedCopyWithImpl<$Res>
    implements $SequencerEvent_DecisionLoggedCopyWith<$Res> {
  _$SequencerEvent_DecisionLoggedCopyWithImpl(this._self, this._then);

  final SequencerEvent_DecisionLogged _self;
  final $Res Function(SequencerEvent_DecisionLogged) _then;

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? timestampIso = null,Object? category = null,Object? summary = null,Object? detailsJson = null,Object? nodeId = freezed,Object? sequenceRunId = freezed,Object? notice = freezed,Object? stop = freezed,}) {
  return _then(SequencerEvent_DecisionLogged(
timestampIso: null == timestampIso ? _self.timestampIso : timestampIso // ignore: cast_nullable_to_non_nullable
as String,category: null == category ? _self.category : category // ignore: cast_nullable_to_non_nullable
as String,summary: null == summary ? _self.summary : summary // ignore: cast_nullable_to_non_nullable
as String,detailsJson: null == detailsJson ? _self.detailsJson : detailsJson // ignore: cast_nullable_to_non_nullable
as String,nodeId: freezed == nodeId ? _self.nodeId : nodeId // ignore: cast_nullable_to_non_nullable
as String?,sequenceRunId: freezed == sequenceRunId ? _self.sequenceRunId : sequenceRunId // ignore: cast_nullable_to_non_nullable
as PlatformInt64?,notice: freezed == notice ? _self.notice : notice // ignore: cast_nullable_to_non_nullable
as SequencerNotice?,stop: freezed == stop ? _self.stop : stop // ignore: cast_nullable_to_non_nullable
as SequencerStop?,
  ));
}

/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@override
@pragma('vm:prefer-inline')
$SequencerNoticeCopyWith<$Res>? get notice {
    if (_self.notice == null) {
    return null;
  }

  return $SequencerNoticeCopyWith<$Res>(_self.notice!, (value) {
    return _then(_self.copyWith(notice: value));
  });
}/// Create a copy of SequencerEvent
/// with the given fields replaced by the non-null parameter values.
@override
@pragma('vm:prefer-inline')
$SequencerStopCopyWith<$Res>? get stop {
    if (_self.stop == null) {
    return null;
  }

  return $SequencerStopCopyWith<$Res>(_self.stop!, (value) {
    return _then(_self.copyWith(stop: value));
  });
}
}

/// @nodoc
mixin _$SequencerNotice {





@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SequencerNotice);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'SequencerNotice()';
}


}

/// @nodoc
class $SequencerNoticeCopyWith<$Res>  {
$SequencerNoticeCopyWith(SequencerNotice _, $Res Function(SequencerNotice) __);
}


/// Adds pattern-matching-related methods to [SequencerNotice].
extension SequencerNoticePatterns on SequencerNotice {
/// A variant of `map` that fallback to returning `orElse`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( SequencerNotice_AutofocusContinued value)?  autofocusContinued,TResult Function( SequencerNotice_GuidingResumed value)?  guidingResumed,TResult Function( SequencerNotice_RejectStreak value)?  rejectStreak,TResult Function( SequencerNotice_ProblemNoticed value)?  problemNoticed,TResult Function( SequencerNotice_Suggestion value)?  suggestion,required TResult orElse(),}){
final _that = this;
switch (_that) {
case SequencerNotice_AutofocusContinued() when autofocusContinued != null:
return autofocusContinued(_that);case SequencerNotice_GuidingResumed() when guidingResumed != null:
return guidingResumed(_that);case SequencerNotice_RejectStreak() when rejectStreak != null:
return rejectStreak(_that);case SequencerNotice_ProblemNoticed() when problemNoticed != null:
return problemNoticed(_that);case SequencerNotice_Suggestion() when suggestion != null:
return suggestion(_that);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// Callbacks receives the raw object, upcasted.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case final Subclass2 value:
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( SequencerNotice_AutofocusContinued value)  autofocusContinued,required TResult Function( SequencerNotice_GuidingResumed value)  guidingResumed,required TResult Function( SequencerNotice_RejectStreak value)  rejectStreak,required TResult Function( SequencerNotice_ProblemNoticed value)  problemNoticed,required TResult Function( SequencerNotice_Suggestion value)  suggestion,}){
final _that = this;
switch (_that) {
case SequencerNotice_AutofocusContinued():
return autofocusContinued(_that);case SequencerNotice_GuidingResumed():
return guidingResumed(_that);case SequencerNotice_RejectStreak():
return rejectStreak(_that);case SequencerNotice_ProblemNoticed():
return problemNoticed(_that);case SequencerNotice_Suggestion():
return suggestion(_that);}
}
/// A variant of `map` that fallback to returning `null`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( SequencerNotice_AutofocusContinued value)?  autofocusContinued,TResult? Function( SequencerNotice_GuidingResumed value)?  guidingResumed,TResult? Function( SequencerNotice_RejectStreak value)?  rejectStreak,TResult? Function( SequencerNotice_ProblemNoticed value)?  problemNoticed,TResult? Function( SequencerNotice_Suggestion value)?  suggestion,}){
final _that = this;
switch (_that) {
case SequencerNotice_AutofocusContinued() when autofocusContinued != null:
return autofocusContinued(_that);case SequencerNotice_GuidingResumed() when guidingResumed != null:
return guidingResumed(_that);case SequencerNotice_RejectStreak() when rejectStreak != null:
return rejectStreak(_that);case SequencerNotice_ProblemNoticed() when problemNoticed != null:
return problemNoticed(_that);case SequencerNotice_Suggestion() when suggestion != null:
return suggestion(_that);case _:
  return null;

}
}
/// A variant of `when` that fallback to an `orElse` callback.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function()?  autofocusContinued,TResult Function()?  guidingResumed,TResult Function( int consecutiveRejects,  String reason)?  rejectStreak,TResult Function( String source,  String problem)?  problemNoticed,TResult Function( String source,  String suggestion)?  suggestion,required TResult orElse(),}) {final _that = this;
switch (_that) {
case SequencerNotice_AutofocusContinued() when autofocusContinued != null:
return autofocusContinued();case SequencerNotice_GuidingResumed() when guidingResumed != null:
return guidingResumed();case SequencerNotice_RejectStreak() when rejectStreak != null:
return rejectStreak(_that.consecutiveRejects,_that.reason);case SequencerNotice_ProblemNoticed() when problemNoticed != null:
return problemNoticed(_that.source,_that.problem);case SequencerNotice_Suggestion() when suggestion != null:
return suggestion(_that.source,_that.suggestion);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// As opposed to `map`, this offers destructuring.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case Subclass2(:final field2):
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function()  autofocusContinued,required TResult Function()  guidingResumed,required TResult Function( int consecutiveRejects,  String reason)  rejectStreak,required TResult Function( String source,  String problem)  problemNoticed,required TResult Function( String source,  String suggestion)  suggestion,}) {final _that = this;
switch (_that) {
case SequencerNotice_AutofocusContinued():
return autofocusContinued();case SequencerNotice_GuidingResumed():
return guidingResumed();case SequencerNotice_RejectStreak():
return rejectStreak(_that.consecutiveRejects,_that.reason);case SequencerNotice_ProblemNoticed():
return problemNoticed(_that.source,_that.problem);case SequencerNotice_Suggestion():
return suggestion(_that.source,_that.suggestion);}
}
/// A variant of `when` that fallback to returning `null`
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function()?  autofocusContinued,TResult? Function()?  guidingResumed,TResult? Function( int consecutiveRejects,  String reason)?  rejectStreak,TResult? Function( String source,  String problem)?  problemNoticed,TResult? Function( String source,  String suggestion)?  suggestion,}) {final _that = this;
switch (_that) {
case SequencerNotice_AutofocusContinued() when autofocusContinued != null:
return autofocusContinued();case SequencerNotice_GuidingResumed() when guidingResumed != null:
return guidingResumed();case SequencerNotice_RejectStreak() when rejectStreak != null:
return rejectStreak(_that.consecutiveRejects,_that.reason);case SequencerNotice_ProblemNoticed() when problemNoticed != null:
return problemNoticed(_that.source,_that.problem);case SequencerNotice_Suggestion() when suggestion != null:
return suggestion(_that.source,_that.suggestion);case _:
  return null;

}
}

}

/// @nodoc


class SequencerNotice_AutofocusContinued extends SequencerNotice {
  const SequencerNotice_AutofocusContinued(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SequencerNotice_AutofocusContinued);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'SequencerNotice.autofocusContinued()';
}


}




/// @nodoc


class SequencerNotice_GuidingResumed extends SequencerNotice {
  const SequencerNotice_GuidingResumed(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SequencerNotice_GuidingResumed);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'SequencerNotice.guidingResumed()';
}


}




/// @nodoc


class SequencerNotice_RejectStreak extends SequencerNotice {
  const SequencerNotice_RejectStreak({required this.consecutiveRejects, required this.reason}): super._();
  

 final  int consecutiveRejects;
/// Why the latest frame of the streak was rejected.
 final  String reason;

/// Create a copy of SequencerNotice
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SequencerNotice_RejectStreakCopyWith<SequencerNotice_RejectStreak> get copyWith => _$SequencerNotice_RejectStreakCopyWithImpl<SequencerNotice_RejectStreak>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SequencerNotice_RejectStreak&&(identical(other.consecutiveRejects, consecutiveRejects) || other.consecutiveRejects == consecutiveRejects)&&(identical(other.reason, reason) || other.reason == reason));
}


@override
int get hashCode => Object.hash(runtimeType,consecutiveRejects,reason);

@override
String toString() {
  return 'SequencerNotice.rejectStreak(consecutiveRejects: $consecutiveRejects, reason: $reason)';
}


}

/// @nodoc
abstract mixin class $SequencerNotice_RejectStreakCopyWith<$Res> implements $SequencerNoticeCopyWith<$Res> {
  factory $SequencerNotice_RejectStreakCopyWith(SequencerNotice_RejectStreak value, $Res Function(SequencerNotice_RejectStreak) _then) = _$SequencerNotice_RejectStreakCopyWithImpl;
@useResult
$Res call({
 int consecutiveRejects, String reason
});




}
/// @nodoc
class _$SequencerNotice_RejectStreakCopyWithImpl<$Res>
    implements $SequencerNotice_RejectStreakCopyWith<$Res> {
  _$SequencerNotice_RejectStreakCopyWithImpl(this._self, this._then);

  final SequencerNotice_RejectStreak _self;
  final $Res Function(SequencerNotice_RejectStreak) _then;

/// Create a copy of SequencerNotice
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? consecutiveRejects = null,Object? reason = null,}) {
  return _then(SequencerNotice_RejectStreak(
consecutiveRejects: null == consecutiveRejects ? _self.consecutiveRejects : consecutiveRejects // ignore: cast_nullable_to_non_nullable
as int,reason: null == reason ? _self.reason : reason // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class SequencerNotice_ProblemNoticed extends SequencerNotice {
  const SequencerNotice_ProblemNoticed({required this.source, required this.problem}): super._();
  

/// What noticed the problem.
 final  String source;
/// What it found.
 final  String problem;

/// Create a copy of SequencerNotice
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SequencerNotice_ProblemNoticedCopyWith<SequencerNotice_ProblemNoticed> get copyWith => _$SequencerNotice_ProblemNoticedCopyWithImpl<SequencerNotice_ProblemNoticed>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SequencerNotice_ProblemNoticed&&(identical(other.source, source) || other.source == source)&&(identical(other.problem, problem) || other.problem == problem));
}


@override
int get hashCode => Object.hash(runtimeType,source,problem);

@override
String toString() {
  return 'SequencerNotice.problemNoticed(source: $source, problem: $problem)';
}


}

/// @nodoc
abstract mixin class $SequencerNotice_ProblemNoticedCopyWith<$Res> implements $SequencerNoticeCopyWith<$Res> {
  factory $SequencerNotice_ProblemNoticedCopyWith(SequencerNotice_ProblemNoticed value, $Res Function(SequencerNotice_ProblemNoticed) _then) = _$SequencerNotice_ProblemNoticedCopyWithImpl;
@useResult
$Res call({
 String source, String problem
});




}
/// @nodoc
class _$SequencerNotice_ProblemNoticedCopyWithImpl<$Res>
    implements $SequencerNotice_ProblemNoticedCopyWith<$Res> {
  _$SequencerNotice_ProblemNoticedCopyWithImpl(this._self, this._then);

  final SequencerNotice_ProblemNoticed _self;
  final $Res Function(SequencerNotice_ProblemNoticed) _then;

/// Create a copy of SequencerNotice
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? source = null,Object? problem = null,}) {
  return _then(SequencerNotice_ProblemNoticed(
source: null == source ? _self.source : source // ignore: cast_nullable_to_non_nullable
as String,problem: null == problem ? _self.problem : problem // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class SequencerNotice_Suggestion extends SequencerNotice {
  const SequencerNotice_Suggestion({required this.source, required this.suggestion}): super._();
  

/// What it is about.
 final  String source;
/// What it suggests, and why.
 final  String suggestion;

/// Create a copy of SequencerNotice
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SequencerNotice_SuggestionCopyWith<SequencerNotice_Suggestion> get copyWith => _$SequencerNotice_SuggestionCopyWithImpl<SequencerNotice_Suggestion>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SequencerNotice_Suggestion&&(identical(other.source, source) || other.source == source)&&(identical(other.suggestion, suggestion) || other.suggestion == suggestion));
}


@override
int get hashCode => Object.hash(runtimeType,source,suggestion);

@override
String toString() {
  return 'SequencerNotice.suggestion(source: $source, suggestion: $suggestion)';
}


}

/// @nodoc
abstract mixin class $SequencerNotice_SuggestionCopyWith<$Res> implements $SequencerNoticeCopyWith<$Res> {
  factory $SequencerNotice_SuggestionCopyWith(SequencerNotice_Suggestion value, $Res Function(SequencerNotice_Suggestion) _then) = _$SequencerNotice_SuggestionCopyWithImpl;
@useResult
$Res call({
 String source, String suggestion
});




}
/// @nodoc
class _$SequencerNotice_SuggestionCopyWithImpl<$Res>
    implements $SequencerNotice_SuggestionCopyWith<$Res> {
  _$SequencerNotice_SuggestionCopyWithImpl(this._self, this._then);

  final SequencerNotice_Suggestion _self;
  final $Res Function(SequencerNotice_Suggestion) _then;

/// Create a copy of SequencerNotice
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? source = null,Object? suggestion = null,}) {
  return _then(SequencerNotice_Suggestion(
source: null == source ? _self.source : source // ignore: cast_nullable_to_non_nullable
as String,suggestion: null == suggestion ? _self.suggestion : suggestion // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc
mixin _$SequencerStop {





@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SequencerStop);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'SequencerStop()';
}


}

/// @nodoc
class $SequencerStopCopyWith<$Res>  {
$SequencerStopCopyWith(SequencerStop _, $Res Function(SequencerStop) __);
}


/// Adds pattern-matching-related methods to [SequencerStop].
extension SequencerStopPatterns on SequencerStop {
/// A variant of `map` that fallback to returning `orElse`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( SequencerStop_Canceled value)?  canceled,TResult Function( SequencerStop_Operator value)?  operator_,TResult Function( SequencerStop_Autopilot value)?  autopilot,TResult Function( SequencerStop_System value)?  system,TResult Function( SequencerStop_Trigger value)?  trigger,required TResult orElse(),}){
final _that = this;
switch (_that) {
case SequencerStop_Canceled() when canceled != null:
return canceled(_that);case SequencerStop_Operator() when operator_ != null:
return operator_(_that);case SequencerStop_Autopilot() when autopilot != null:
return autopilot(_that);case SequencerStop_System() when system != null:
return system(_that);case SequencerStop_Trigger() when trigger != null:
return trigger(_that);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// Callbacks receives the raw object, upcasted.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case final Subclass2 value:
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( SequencerStop_Canceled value)  canceled,required TResult Function( SequencerStop_Operator value)  operator_,required TResult Function( SequencerStop_Autopilot value)  autopilot,required TResult Function( SequencerStop_System value)  system,required TResult Function( SequencerStop_Trigger value)  trigger,}){
final _that = this;
switch (_that) {
case SequencerStop_Canceled():
return canceled(_that);case SequencerStop_Operator():
return operator_(_that);case SequencerStop_Autopilot():
return autopilot(_that);case SequencerStop_System():
return system(_that);case SequencerStop_Trigger():
return trigger(_that);}
}
/// A variant of `map` that fallback to returning `null`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( SequencerStop_Canceled value)?  canceled,TResult? Function( SequencerStop_Operator value)?  operator_,TResult? Function( SequencerStop_Autopilot value)?  autopilot,TResult? Function( SequencerStop_System value)?  system,TResult? Function( SequencerStop_Trigger value)?  trigger,}){
final _that = this;
switch (_that) {
case SequencerStop_Canceled() when canceled != null:
return canceled(_that);case SequencerStop_Operator() when operator_ != null:
return operator_(_that);case SequencerStop_Autopilot() when autopilot != null:
return autopilot(_that);case SequencerStop_System() when system != null:
return system(_that);case SequencerStop_Trigger() when trigger != null:
return trigger(_that);case _:
  return null;

}
}
/// A variant of `when` that fallback to an `orElse` callback.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function()?  canceled,TResult Function()?  operator_,TResult Function()?  autopilot,TResult Function( String origin)?  system,TResult Function( String triggerId,  String triggerName,  SequencerNightEnd? nightEnd)?  trigger,required TResult orElse(),}) {final _that = this;
switch (_that) {
case SequencerStop_Canceled() when canceled != null:
return canceled();case SequencerStop_Operator() when operator_ != null:
return operator_();case SequencerStop_Autopilot() when autopilot != null:
return autopilot();case SequencerStop_System() when system != null:
return system(_that.origin);case SequencerStop_Trigger() when trigger != null:
return trigger(_that.triggerId,_that.triggerName,_that.nightEnd);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// As opposed to `map`, this offers destructuring.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case Subclass2(:final field2):
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function()  canceled,required TResult Function()  operator_,required TResult Function()  autopilot,required TResult Function( String origin)  system,required TResult Function( String triggerId,  String triggerName,  SequencerNightEnd? nightEnd)  trigger,}) {final _that = this;
switch (_that) {
case SequencerStop_Canceled():
return canceled();case SequencerStop_Operator():
return operator_();case SequencerStop_Autopilot():
return autopilot();case SequencerStop_System():
return system(_that.origin);case SequencerStop_Trigger():
return trigger(_that.triggerId,_that.triggerName,_that.nightEnd);}
}
/// A variant of `when` that fallback to returning `null`
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function()?  canceled,TResult? Function()?  operator_,TResult? Function()?  autopilot,TResult? Function( String origin)?  system,TResult? Function( String triggerId,  String triggerName,  SequencerNightEnd? nightEnd)?  trigger,}) {final _that = this;
switch (_that) {
case SequencerStop_Canceled() when canceled != null:
return canceled();case SequencerStop_Operator() when operator_ != null:
return operator_();case SequencerStop_Autopilot() when autopilot != null:
return autopilot();case SequencerStop_System() when system != null:
return system(_that.origin);case SequencerStop_Trigger() when trigger != null:
return trigger(_that.triggerId,_that.triggerName,_that.nightEnd);case _:
  return null;

}
}

}

/// @nodoc


class SequencerStop_Canceled extends SequencerStop {
  const SequencerStop_Canceled(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SequencerStop_Canceled);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'SequencerStop.canceled()';
}


}




/// @nodoc


class SequencerStop_Operator extends SequencerStop {
  const SequencerStop_Operator(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SequencerStop_Operator);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'SequencerStop.operator_()';
}


}




/// @nodoc


class SequencerStop_Autopilot extends SequencerStop {
  const SequencerStop_Autopilot(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SequencerStop_Autopilot);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'SequencerStop.autopilot()';
}


}




/// @nodoc


class SequencerStop_System extends SequencerStop {
  const SequencerStop_System({required this.origin}): super._();
  

/// The caller the stop was given ("rollback", "disk-watchdog").
 final  String origin;

/// Create a copy of SequencerStop
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SequencerStop_SystemCopyWith<SequencerStop_System> get copyWith => _$SequencerStop_SystemCopyWithImpl<SequencerStop_System>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SequencerStop_System&&(identical(other.origin, origin) || other.origin == origin));
}


@override
int get hashCode => Object.hash(runtimeType,origin);

@override
String toString() {
  return 'SequencerStop.system(origin: $origin)';
}


}

/// @nodoc
abstract mixin class $SequencerStop_SystemCopyWith<$Res> implements $SequencerStopCopyWith<$Res> {
  factory $SequencerStop_SystemCopyWith(SequencerStop_System value, $Res Function(SequencerStop_System) _then) = _$SequencerStop_SystemCopyWithImpl;
@useResult
$Res call({
 String origin
});




}
/// @nodoc
class _$SequencerStop_SystemCopyWithImpl<$Res>
    implements $SequencerStop_SystemCopyWith<$Res> {
  _$SequencerStop_SystemCopyWithImpl(this._self, this._then);

  final SequencerStop_System _self;
  final $Res Function(SequencerStop_System) _then;

/// Create a copy of SequencerStop
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? origin = null,}) {
  return _then(SequencerStop_System(
origin: null == origin ? _self.origin : origin // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class SequencerStop_Trigger extends SequencerStop {
  const SequencerStop_Trigger({required this.triggerId, required this.triggerName, this.nightEnd}): super._();
  

 final  String triggerId;
 final  String triggerName;
/// Why the run's end is also the night's; `None` when it ends only
/// the run.
 final  SequencerNightEnd? nightEnd;

/// Create a copy of SequencerStop
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SequencerStop_TriggerCopyWith<SequencerStop_Trigger> get copyWith => _$SequencerStop_TriggerCopyWithImpl<SequencerStop_Trigger>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SequencerStop_Trigger&&(identical(other.triggerId, triggerId) || other.triggerId == triggerId)&&(identical(other.triggerName, triggerName) || other.triggerName == triggerName)&&(identical(other.nightEnd, nightEnd) || other.nightEnd == nightEnd));
}


@override
int get hashCode => Object.hash(runtimeType,triggerId,triggerName,nightEnd);

@override
String toString() {
  return 'SequencerStop.trigger(triggerId: $triggerId, triggerName: $triggerName, nightEnd: $nightEnd)';
}


}

/// @nodoc
abstract mixin class $SequencerStop_TriggerCopyWith<$Res> implements $SequencerStopCopyWith<$Res> {
  factory $SequencerStop_TriggerCopyWith(SequencerStop_Trigger value, $Res Function(SequencerStop_Trigger) _then) = _$SequencerStop_TriggerCopyWithImpl;
@useResult
$Res call({
 String triggerId, String triggerName, SequencerNightEnd? nightEnd
});




}
/// @nodoc
class _$SequencerStop_TriggerCopyWithImpl<$Res>
    implements $SequencerStop_TriggerCopyWith<$Res> {
  _$SequencerStop_TriggerCopyWithImpl(this._self, this._then);

  final SequencerStop_Trigger _self;
  final $Res Function(SequencerStop_Trigger) _then;

/// Create a copy of SequencerStop
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? triggerId = null,Object? triggerName = null,Object? nightEnd = freezed,}) {
  return _then(SequencerStop_Trigger(
triggerId: null == triggerId ? _self.triggerId : triggerId // ignore: cast_nullable_to_non_nullable
as String,triggerName: null == triggerName ? _self.triggerName : triggerName // ignore: cast_nullable_to_non_nullable
as String,nightEnd: freezed == nightEnd ? _self.nightEnd : nightEnd // ignore: cast_nullable_to_non_nullable
as SequencerNightEnd?,
  ));
}


}

// dart format on

import 'dart:convert';

import 'package:tkcms_common/tkcms_api.dart';

import 'job_exception.dart';
import 'job_service.dart';

/// Command: a job and its estimate, query [ApiJobQuery], result
/// [ApiJobResult].
const apiCommandJobGet = 'job/get';

/// Command: a file of a job, query [ApiJobFileQuery], result
/// [ApiJobFileResult].
const apiCommandJobFileGet = 'job/file/get';

/// Command: cancel a job, query [ApiJobQuery], result [ApiJobResult].
const apiCommandJobCancel = 'job/cancel';

var _jobApiBuildersInitialized = false;

/// Registers the job api models, idempotent.
void initTkCmsJobApiBuilders() {
  if (_jobApiBuildersInitialized) {
    return;
  }
  _jobApiBuildersInitialized = true;
  cvAddConstructors([
    ApiJobQuery.new,
    ApiJobFileQuery.new,
    ApiJobResult.new,
    ApiJobFileResult.new,
  ]);
}

/// The query naming a job.
class ApiJobQuery extends ApiQuery {
  /// The job id.
  late final jobId = CvField<String>('jobId');

  @override
  late final CvFields fields = [jobId];
}

/// The query naming a file of a job.
class ApiJobFileQuery extends ApiQuery {
  /// The job id.
  late final jobId = CvField<String>('jobId');

  /// The file name.
  late final name = CvField<String>('name');

  @override
  late final CvFields fields = [jobId, name];
}

/// A job as told to its client: its status and, while it is queued or
/// running, its estimate (durations in milliseconds).
class ApiJobResult extends ApiResult {
  /// The job id.
  late final jobId = CvField<String>('jobId');

  /// The status name: queued, running, done, failed or canceled.
  late final status = CvField<String>('status');

  /// Advance of a running job, 0 to 1.
  late final progress = CvField<double>('progress');

  /// The error code of a failed job.
  late final errorCode = CvField<String>('errorCode');

  /// The error message of a failed job.
  late final errorMessage = CvField<String>('errorMessage');

  /// What the job produced, as stored in the job.
  late final output = CvField<Model>('output');

  /// The jobs waiting before this one.
  late final ahead = CvField<int>('ahead');

  /// The jobs running now.
  late final running = CvField<int>('running');

  /// How many jobs run at the same time.
  late final concurrency = CvField<int>('concurrency');

  /// The mean duration of a job.
  late final avgDurationMs = CvField<int>('avgDurationMs');

  /// When the job starts, 0 when it is running.
  late final startInMs = CvField<int>('startInMs');

  /// When the job is done.
  late final doneInMs = CvField<int>('doneInMs');

  /// Time left of a running job.
  late final leftMs = CvField<int>('leftMs');

  @override
  late final CvFields fields = [
    jobId,
    status,
    progress,
    errorCode,
    errorMessage,
    output,
    ahead,
    running,
    concurrency,
    avgDurationMs,
    startInMs,
    doneInMs,
    leftMs,
  ];
}

/// A file of a job.
class ApiJobFileResult extends ApiResult {
  /// The mime type of the content.
  late final mimeType = CvField<String>('mimeType');

  /// The content, base64 encoded.
  late final content = CvField<String>('content');

  @override
  late final CvFields fields = [mimeType, content];
}

/// The [ApiJobResult] telling [info]: the estimate fields are null once the
/// job is ended, `progress` is the estimate one while there is one, else the
/// one stored in the job.
ApiJobResult apiJobResultFromInfo(TkCmsJobInfo info) {
  final job = info.job;
  final estimate = info.estimate;
  return ApiJobResult()
    ..jobId.v = info.jobId
    ..status.v = job.status.v
    ..progress.v = estimate?.progress ?? job.progress.v
    ..errorCode.v = job.errorCode.v
    ..errorMessage.v = job.errorMessage.v
    ..output.v = job.output.v
    ..ahead.v = estimate?.ahead
    ..running.v = estimate?.running
    ..concurrency.v = estimate?.concurrency
    ..avgDurationMs.v = estimate?.avgDurationMs
    ..startInMs.v = estimate?.startInMs
    ..doneInMs.v = estimate?.doneInMs
    ..leftMs.v = estimate?.leftMs;
}

/// The [ApiException] telling [e]: its code and message, always `noRetry`.
///
/// Every job error is definitive (not found, queue full, not running...):
/// retrying within seconds cannot help, whatever the `noRetry` of [e], which
/// keeps its runner meaning (do not retry the task).
ApiException apiExceptionFromJobException(TkCmsJobException e) => ApiException(
  error: ApiError()
    ..code.v = e.code
    ..message.v = e.message
    ..noRetry.v = true,
);

/// The job commands of a [TkCmsApiServiceBaseV2].
extension TkCmsJobApiServiceExt on TkCmsApiServiceBaseV2 {
  /// The job [jobId] and its estimate, `job_not_found` throws an
  /// [ApiException].
  Future<ApiJobResult> getJob(String jobId) {
    initTkCmsJobApiBuilders();
    return getApiResult<ApiJobResult>(
      ApiRequest()
        ..command.v = apiCommandJobGet
        ..data.v = (ApiJobQuery()..jobId.v = jobId).toMap(),
    );
  }

  /// The file [name] of the job [jobId].
  Future<ApiJobFileResult> getJobFile(String jobId, String name) {
    initTkCmsJobApiBuilders();
    return getApiResult<ApiJobFileResult>(
      ApiRequest()
        ..command.v = apiCommandJobFileGet
        ..data.v =
            (ApiJobFileQuery()
                  ..jobId.v = jobId
                  ..name.v = name)
                .toMap(),
    );
  }

  /// Cancels the job [jobId] (no effect on an ended job) and tells it.
  Future<ApiJobResult> cancelJob(String jobId) {
    initTkCmsJobApiBuilders();
    return getApiResult<ApiJobResult>(
      ApiRequest()
        ..command.v = apiCommandJobCancel
        ..data.v = (ApiJobQuery()..jobId.v = jobId).toMap(),
    );
  }
}

/// The base64 content of [bytes], as in [ApiJobFileResult.content]; used by
/// the server mixin, not exported.
String apiJobFileContent(List<int> bytes) => base64Encode(bytes);

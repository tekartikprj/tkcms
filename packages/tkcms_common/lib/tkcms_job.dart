/// A generic job queue: the queue definition, the job models and their
/// firestore paths, the estimate shown to the client, and the service that
/// creates, follows, cancels, runs the steps of and cleans the jobs, and the
/// runner that runs them with the handlers of their queues; the api models,
/// the client methods and the server mixin answering the job commands.
library;

export 'src/job/job_api.dart'
    show
        ApiJobFileQuery,
        ApiJobFileResult,
        ApiJobQuery,
        ApiJobResult,
        TkCmsJobApiServiceExt,
        apiCommandJobCancel,
        apiCommandJobFileGet,
        apiCommandJobGet,
        apiExceptionFromJobException,
        apiJobResultFromInfo,
        initTkCmsJobApiBuilders;
export 'src/job/job_estimate.dart'
    show
        TkCmsJobEstimate,
        tkCmsJobAverageDuration,
        tkCmsJobEstimateRunning,
        tkCmsJobEstimateWaiting;
export 'src/job/job_exception.dart'
    show
        TkCmsJobException,
        tkCmsJobErrorFailed,
        tkCmsJobErrorFileNotFound,
        tkCmsJobErrorFileTooLarge,
        tkCmsJobErrorLaunchFailed,
        tkCmsJobErrorNotFound,
        tkCmsJobErrorNotRunning,
        tkCmsJobErrorQueueFull,
        tkCmsJobErrorTimeout;
export 'src/job/job_models.dart'
    show
        TkCmsFsJob,
        TkCmsFsJobFile,
        TkCmsFsJobQueueState,
        TkCmsJobFirestorePaths,
        TkCmsJobStatus,
        initTkCmsJobBuilders;
export 'src/job/job_queue_def.dart' show TkCmsJobQueueDef;
export 'src/job/job_runner.dart'
    show TkCmsJobContext, TkCmsJobHandler, TkCmsJobResult, TkCmsJobRunner;
export 'src/job/job_server.dart' show TkCmsJobServerAppMixin;
export 'src/job/job_service.dart'
    show
        TkCmsJobFileData,
        TkCmsJobInfo,
        TkCmsJobService,
        tkCmsJobTaskJobIdKey,
        tkCmsJobTaskQueueIdKey;

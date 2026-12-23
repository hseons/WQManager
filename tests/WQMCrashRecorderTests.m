#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <fcntl.h>
#import <spawn.h>
#import <sys/wait.h>
#import "WQMCrashRecorder.h"

extern char **environ;

static NSUInteger gFailures = 0;

static void WQMAssert(BOOL condition, NSString *message)
{
    if (condition) return;
    gFailures++;
    fprintf(stderr, "FAIL: %s\n", message.UTF8String);
}

/// What the child runs: install the recorder in `directory`, then end as `mode` says.
static int WQMCrashChild(NSString *mode, NSString *directory)
{
    WQMCrashInstall(directory, @"WQManager 9.9.9 (99)\niOS test\nDevice test");
    if ([mode isEqualToString:@"exception"]) {
        // The reason holds what a real one could: a path and another app's identifier.
        @throw [NSException exceptionWithName:@"WQMTestException"
                                       reason:@"/var/mobile/Containers/Data/Application/com.example.private/Documents/secret.db"
                                     userInfo:nil];
    }
    if ([mode isEqualToString:@"signal"]) {
        volatile int *nowhere = (volatile int *)(uintptr_t)8;
        *nowhere = 1;
    }
    return 0;
}

/// Runs this test binary as a child in `mode`; returns its wait status.
static int WQMRunChild(const char *self, NSString *mode, NSString *directory)
{
    char *arguments[] = { (char *)self, "child", (char *)mode.UTF8String, (char *)directory.fileSystemRepresentation, NULL };
    // The system prints an uncaught exception to stderr on its own; keep the test output clean.
    posix_spawn_file_actions_t actions;
    posix_spawn_file_actions_init(&actions);
    posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0);
    pid_t pid = 0;
    int spawned = posix_spawn(&pid, self, &actions, NULL, arguments, environ);
    posix_spawn_file_actions_destroy(&actions);
    if (spawned != 0) return -1;
    int status = 0;
    while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {}
    return status;
}

int main(int argc, char *argv[])
{
    @autoreleasepool {
        if (argc == 4 && !strcmp(argv[1], "child")) return WQMCrashChild(@(argv[2]), @(argv[3]));

        NSFileManager *fm = NSFileManager.defaultManager;
        NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];

        // Nothing recorded yet: no report.
        NSString *fresh = [root stringByAppendingPathComponent:@"fresh"];
        WQMAssert(WQMCrashUnrecordedReport(fresh) == nil, @"a folder that was never used has no report");

        // A run that ends normally leaves an empty file: no report.
        NSString *normal = [root stringByAppendingPathComponent:@"normal"];
        int status = WQMRunChild(argv[0], @"normal", normal);
        WQMAssert(WIFEXITED(status) && WEXITSTATUS(status) == 0, @"the normal child should exit cleanly");
        WQMAssert([fm fileExistsAtPath:[normal stringByAppendingPathComponent:@"crash-pending.txt"]],
                  @"installing makes the pending file up front");
        WQMAssert(WQMCrashUnrecordedReport(normal) == nil, @"a run that ended normally leaves no report");

        // An uncaught exception: its name and stack, never its reason.
        NSString *thrown = [root stringByAppendingPathComponent:@"exception"];
        status = WQMRunChild(argv[0], @"exception", thrown);
        WQMAssert(WIFSIGNALED(status), @"the exception child should end on a signal (abort)");
        NSString *report = WQMCrashUnrecordedReport(thrown);
        WQMAssert([report hasPrefix:@"WQManager 9.9.9 (99)"], @"the report starts with the header");
        WQMAssert([report containsString:@"Code loaded at 0x"], @"the report says where the code was loaded");
        // The image the recorder is in (here this test binary), by its file name only, never a
        // folder. The address differs per process, so only its form is checked.
        Dl_info image;
        dladdr((const void *)&WQMCrashInstall, &image);
        NSString *imageName = @(image.dli_fname).lastPathComponent;
        NSString *pattern = [NSString stringWithFormat:@"(?m)^Code loaded at 0x[0-9a-f]+ \\(slide 0x[0-9a-f]+, %@\\)$",
                             [NSRegularExpression escapedPatternForString:imageName]];
        WQMAssert(report && [report rangeOfString:pattern options:NSRegularExpressionSearch].location != NSNotFound,
                  @"the load line names the recorder's own image");
        WQMAssert(![report containsString:@(image.dli_fname).stringByDeletingLastPathComponent],
                  @"the report never carries the image's folder");
        WQMAssert([report containsString:@"Uncaught exception WQMTestException"], @"the report names the exception");
        WQMAssert([report containsString:@"Stack where it was raised:"], @"the report carries the stack");
        WQMAssert(![report containsString:@"com.example.private"] && ![report containsString:@"secret.db"] &&
                  ![report containsString:@"/var/mobile"], @"the exception's reason must not reach the report");
        WQMAssert([WQMCrashSummaryLine(report ?: @"") isEqualToString:@"Uncaught exception WQMTestException"],
                  @"the summary line is the exception line");
        WQMAssert([WQMCrashUnrecordedReport(thrown) isEqualToString:report ?: @""],
                  @"a report not in History yet comes again on the next launch");
        WQMCrashMarkRecorded(thrown);
        WQMAssert(WQMCrashUnrecordedReport(thrown) == nil, @"a recorded report does not come again");
        WQMAssert([[NSString stringWithContentsOfFile:[thrown stringByAppendingPathComponent:@"last-crash.txt"]
                                             encoding:NSUTF8StringEncoding error:nil] containsString:@"WQMTestException"],
                  @"the recorded report stays as last-crash.txt");

        // A fatal signal: its name, the address, the registers.
        NSString *signalled = [root stringByAppendingPathComponent:@"signal"];
        status = WQMRunChild(argv[0], @"signal", signalled);
        WQMAssert(WIFSIGNALED(status) && (WTERMSIG(status) == SIGSEGV || WTERMSIG(status) == SIGBUS),
                  @"the signal child should still end on its signal (the previous handler runs)");
        report = WQMCrashUnrecordedReport(signalled);
        NSString *summary = WQMCrashSummaryLine(report ?: @"");
        WQMAssert([summary isEqualToString:@"Crashed with SIGSEGV at address 0x8"] ||
                  [summary isEqualToString:@"Crashed with SIGBUS at address 0x8"],
                  [NSString stringWithFormat:@"the summary names the signal and address, got %@", summary]);
        WQMAssert([report containsString:@"Registers of the crashed thread:"], @"the report carries the registers");

        // Two crashes before the first got into History: the newer report is the one kept.
        NSString *twice = [root stringByAppendingPathComponent:@"twice"];
        WQMRunChild(argv[0], @"exception", twice);
        WQMAssert([WQMCrashSummaryLine(WQMCrashUnrecordedReport(twice) ?: @"") hasPrefix:@"Uncaught exception"],
                  @"the first crash is waiting to be recorded");
        WQMRunChild(argv[0], @"signal", twice);
        WQMAssert([WQMCrashSummaryLine(WQMCrashUnrecordedReport(twice) ?: @"") hasPrefix:@"Crashed with SIG"],
                  @"a newer crash replaces the one still waiting");
        WQMAssert([WQMCrashSummaryLine(WQMCrashUnrecordedReport(twice) ?: @"") hasPrefix:@"Crashed with SIG"],
                  @"and keeps waiting until it is recorded");

        WQMAssert(WQMCrashSummaryLine(@"WQManager 1 (1)\nnothing here") == nil, @"no summary in a report without one");

        [fm removeItemAtPath:root error:nil];
        if (gFailures) {
            fprintf(stderr, "%lu crash recorder test(s) failed\n", (unsigned long)gFailures);
            return 1;
        }
        printf("WQM crash recorder tests passed\n");
    }
    return 0;
}

#!/usr/bin/perl
# A private process group contains the case and its ordinary descendants. The
# parent never reads a child output pipe and always bounds shutdown as well.
use strict;
use warnings;
use POSIX qw(setsid WNOHANG _exit);
use Time::HiRes qw(alarm sleep);

my $seconds = shift @ARGV;
die "Usage: case-timeout.pl SECONDS COMMAND [ARG ...]\n"
    unless defined($seconds) && $seconds =~ /^[1-9][0-9]*$/ && @ARGV;
my ($pid, $reaped, $result) = (undef, 0, 125);
eval {
    local $SIG{ALRM} = sub { $result = 124; die "timeout\n"; };
    local $SIG{INT} = sub { $result = 130; die "interrupted\n"; };
    local $SIG{TERM} = sub { $result = 143; die "terminated\n"; };
    local $SIG{HUP} = sub { $result = 129; die "hangup\n"; };
    alarm($seconds);
    $pid = fork();
    die "fork: $!\n" unless defined($pid);
    if ($pid == 0) {
        alarm(0);
        $SIG{$_} = 'DEFAULT' for qw(ALRM INT TERM HUP);
        my $session = setsid();
        unless (defined($session) && $session >= 0) { warn "setsid: $!\n"; _exit(125); }
        open(STDIN, '<', '/dev/null') or _exit(125);
        exec { $ARGV[0] } @ARGV or do { warn "exec: $!\n"; _exit(127); };
    }
    waitpid($pid, 0) == $pid or die "waitpid: $!\n";
    my $status = $?;
    $reaped = 1;
    $result = ($status & 127) ? 128 + ($status & 127) : $status >> 8;
    alarm(0);
};
my $error = $@;
alarm(0);
warn "TEST TIMEOUT after $seconds seconds\n" if $result == 124;
warn $error if $error && $result != 124;

if (defined($pid) && $pid > 0) {
    # Also clean up on success/assertion failure, even if Bash's EXIT trap was
    # replaced. Only signal the group created above, never name-matched PIDs.
    $SIG{$_} = 'IGNORE' for qw(INT TERM HUP);
    kill 'TERM', -$pid;
    kill 'TERM', $pid unless $reaped; # covers interruption before setsid
    eval {
        local $SIG{ALRM} = sub { die "cleanup deadline\n"; };
        alarm(10); # allows bounded-command.py's five-second shutdown to finish
        while (kill(0, -$pid) || (!$reaped && kill(0, $pid))) {
            $reaped = 1 if !$reaped && waitpid($pid, WNOHANG) == $pid;
            sleep(0.05);
        }
        alarm(0);
    };
    alarm(0);
    kill 'KILL', -$pid;
    kill 'KILL', $pid unless $reaped;
    # Do not introduce an unbounded wait after the deadline.
    waitpid($pid, WNOHANG) unless $reaped;
}
exit($result);

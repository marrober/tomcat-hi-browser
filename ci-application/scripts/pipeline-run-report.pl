#!/usr/bin/env perl

use strict;
use warnings;
use JSON::PP qw(decode_json);

# Reports every PipelineRun in the current OpenShift namespace.  Use -n to
# override the namespace selected by `oc project`.

my $namespace;
while (@ARGV) {
    my $arg = shift @ARGV;
    if ($arg eq '-n' || $arg eq '--namespace') {
        $namespace = shift @ARGV // die "Missing namespace after $arg\n";
    }
    elsif ($arg eq '-h' || $arg eq '--help') {
        print "Usage: $0 [-n|--namespace NAMESPACE]\n";
        exit 0;
    }
    else {
        die "Unknown argument: $arg\n";
    }
}

sub command_output {
    my (@command) = @_;
    open my $fh, '-|', @command
        or die "Cannot run '@command': $!\n";
    local $/;
    my $output = <$fh> // '';
    close $fh;
    die "Command failed (@command), exit status " . ($? >> 8) . "\n" if $? != 0;
    return $output;
}

sub oc_json {
    my (@args) = @_;
    return decode_json(command_output('oc', '-n', $namespace, @args, '-o', 'json'));
}

$namespace //= command_output('oc', 'project', '-q');
$namespace =~ s/\s+\z//;
die "No current OpenShift namespace. Select one with 'oc project NAME' or use -n.\n"
    unless length $namespace;

my $pipeline_runs = oc_json('get', 'pipelineruns');
my @runs = sort {
       ($a->{status}{startTime} // '') cmp ($b->{status}{startTime} // '')
    || ($a->{metadata}{name} // '') cmp ($b->{metadata}{name} // '')
} @{ $pipeline_runs->{items} // [] };

print "Namespace: $namespace\n";
print "PipelineRuns: " . scalar(@runs) . "\n\n";

for my $run (@runs) {
    my $name = $run->{metadata}{name} // '<unnamed>';
    my %parameter = map {
        (($_->{name} // '') => (defined $_->{value} ? $_->{value} : ''))
    } @{ $run->{spec}{params} // [] };

    my $base_image = join '/', $parameter{tomcat_image_repo} // '<missing repo>',
                                  $parameter{tomcat_image_name} // '<missing name>';
    $base_image .= ':' . ($parameter{tomcat_image_tag} // '<missing tag>');

    print "PipelineRun: $name\n";
    print "  Started: " . ($run->{status}{startTime} // '<not started>') . "\n";
    print "  Completed: " . ($run->{status}{completionTime} // '<not completed>') . "\n";
    print "  Node.js base image: $base_image\n";

    my $pipeline_results = $run->{status}{pipelineResults} // [];
    print "  Pipeline results (" . scalar(@$pipeline_results) . "):\n";
    if (@$pipeline_results) {
        for my $result (@$pipeline_results) {
            printf "    %s: %s\n", $result->{name} // '<unnamed>',
                defined $result->{value} ? $result->{value} : '<empty>';
        }
    }
    else {
        print "    <none>\n";
    }

    my ($child) = grep {
        my $pipeline_task = $_->{pipelineTaskName} // '';
        my $child_name = $_->{name} // '';
        $pipeline_task =~ /^compare-violations?$/ || $child_name =~ /-compare-violations?\z/
    } @{ $run->{status}{childReferences} // [] };

    if (!$child) {
        print "  Compare-violations TaskRun: <not found>\n\n";
        next;
    }

    my $taskrun_name = $child->{name};
    print "  Compare-violations TaskRun: $taskrun_name\n";

    my $taskrun;
    eval { $taskrun = oc_json('get', 'taskrun', $taskrun_name); 1 }
        or do {
            my $error = $@ || 'unknown error';
            $error =~ s/\s+\z//;
            print "    Unable to read TaskRun: $error\n\n";
            next;
        };

    # The compare task writes its human-readable table to its pod log rather
    # than to status.taskResults.  Obtain every pod for the TaskRun and print
    # that text directly after the PipelineRun information.
    my $pods;
    eval {
        $pods = oc_json('get', 'pods', '-l', "tekton.dev/taskRun=$taskrun_name");
        1;
    } or do {
        my $error = $@ || 'unknown error';
        $error =~ s/\s+\z//;
        print "    TaskRun text output unavailable: $error\n\n";
        next;
    };

    my @pods = @{ $pods->{items} // [] };
    if (!@pods) {
        print "    TaskRun text output: <no pod found>\n\n";
        next;
    }

    for my $pod (@pods) {
        my $pod_name = $pod->{metadata}{name} // next;
        print "    TaskRun text output from pod $pod_name:\n";
        my $output;
        eval {
            $output = command_output('oc', '-n', $namespace, 'logs', "pod/$pod_name", '--all-containers=true');
            1;
        } or do {
            my $error = $@ || 'unknown error';
            $error =~ s/\s+\z//;
            print "      <unable to read logs: $error>\n";
            next;
        };
        $output =~ s/^/      /mg;
        print $output || "      <empty log>\n";
        print "\n" unless $output =~ /\n\z/;
    }

    print "\n---------------------------------------------------------------------------\n";
}

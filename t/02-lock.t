use strict;
use warnings;
use Test::More;
use lib 'lib';
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use PerlLock::Lock;

my $tmp   = tempdir(CLEANUP => 1);
my $local = "$tmp/local";

sub fixture {
    my ($dir, $json) = @_;
    my $path = "$local/lib/perl5/x86_64-linux/.meta/$dir";
    make_path($path);
    open my $fh, '>', "$path/install.json" or die $!;
    print {$fh} $json;
    close $fh;
}

fixture('JSON-PP-4.16', <<'J');
{"name":"JSON::PP","version":"4.16","dist":"JSON-PP-4.16",
 "pathname":"M/MA/MAKAMAKA/JSON-PP-4.16.tar.gz",
 "provides":{"JSON::PP":{"file":"lib/JSON/PP.pm","version":"4.16"},
             "JSON::PP::Boolean":{"file":"lib/JSON/PP/Boolean.pm","version":"4.16"}}}
J

fixture('Try-Tiny-0.31', <<'J');
{"name":"Try::Tiny","version":"0.31","dist":"Try-Tiny-0.31",
 "pathname":"E/ET/ETHER/Try-Tiny-0.31.tar.gz",
 "provides":{"Try::Tiny":{"file":"lib/Try/Tiny.pm","version":"0.31"}}}
J

is_deeply( PerlLock::Lock->read_installs("$tmp/nope"), {}, 'missing dir gives empty' );

my $d = PerlLock::Lock->read_installs($local);
is_deeply [ sort keys %$d ], [ 'JSON-PP-4.16', 'Try-Tiny-0.31' ], 'both dists found';
is $d->{'JSON-PP-4.16'}{pathname}, 'M/MA/MAKAMAKA/JSON-PP-4.16.tar.gz', 'pathname kept';
is_deeply $d->{'JSON-PP-4.16'}{provides},
    { 'JSON::PP' => '4.16', 'JSON::PP::Boolean' => '4.16' }, 'provides flattened';

my $lock = "$tmp/perl.lock";
PerlLock::Lock->write_lock($lock, $d);
ok -f $lock, 'lock written';
ok !-e "$lock.tmp", 'temp file removed';
is_deeply(PerlLock::Lock->read_lock($lock), $d, "round trip");

my $first = do { local (@ARGV, $/) = $lock; <> };
PerlLock::Lock->write_lock($lock, PerlLock::Lock->read_installs($local));
my $second = do { local (@ARGV, $/) = $lock; <> };
is $second, $first, 'output is deterministic';

fixture('Broken-1', '{not json');
ok !eval { PerlLock::Lock->read_installs($local); 1 }, 'bad install.json dies';
like $@, qr/Invalid JSON/, 'error is clear';

done_testing;

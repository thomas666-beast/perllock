use strict;
use warnings;
use Test::More;
use lib 'lib';
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use Fcntl qw(:flock);
use JSON::PP ();
use PerlLock;
use PerlLock::CLI;

our $FAIL = 0;
our $DIST_PATH = 'E/ET/ETHER/Try-Tiny-0.31.tar.gz';

sub fake_runner {
    my ($calls) = @_;
    return sub {
        my @c = @_;
        push @$calls, \@c;
        return 256 if $FAIL;
        my ($i) = grep { $c[$_] eq '-L' } 0 .. $#c;
        my $meta = "$c[$i+1]/lib/perl5/x86_64-linux/.meta/Try-Tiny-0.31";
        make_path($meta);
        open my $fh, '>', "$meta/install.json" or die $!;
        print {$fh} JSON::PP::encode_json({
            name => 'Try::Tiny', version => '0.31', dist => 'Try-Tiny-0.31',
            pathname => $DIST_PATH,
            provides => { 'Try::Tiny' => { file => 'lib/Try/Tiny.pm', version => '0.31' } },
        });
        close $fh;
        return 0;
    };
}

sub project {
    my %o = @_;
    my $p = tempdir(CLEANUP => 1);
    if ($o{cpanfile}) { open my $f, '>', "$p/cpanfile" or die; print {$f} "requires 'Try::Tiny';\n"; close $f }
    return $p;
}

sub slurp { open my $f, '<', $_[0] or die "$_[0]: $!"; local $/; <$f> }

my $p = project(cpanfile => 1);
my @calls;
PerlLock->new(root => $p, runner => fake_runner(\@calls))->install;
ok(-d "$p/local", 'first install creates local');
ok(!-e "$p/local.tmp", 'no leftover local.tmp');
ok(-f "$p/perl.lock", 'lock written');
like(join(' ', @{ $calls[0] }), qr/Try::Tiny/, 'unlocked install passes cpanfile modules');
is_deeply([ sort keys %{ PerlLock::Lock->read_lock("$p/perl.lock") } ], ['Try-Tiny-0.31'], 'lock content');
my $lock1 = slurp("$p/perl.lock");

open my $m, '>', "$p/local/marker" or die; close $m;
@calls = ();
PerlLock->new(root => $p, runner => fake_runner(\@calls))->install;
my $cmd = join ' ', @{ $calls[0] };
like($cmd, qr/--mirror-index/, 'locked install uses index');
like($cmd, qr/Try::Tiny/, 'locked install targets main module');
unlike($cmd, qr/--installdeps/, 'locked install skips installdeps');
ok(!-e "$p/local/marker", 'local replaced by fresh build');
is(slurp("$p/perl.lock"), $lock1, 'lock unchanged by locked install');

open $m, '>', "$p/local/marker" or die; close $m;
{
    local $FAIL = 1;
    ok(!eval { PerlLock->new(root => $p, runner => fake_runner([]))->install; 1 }, 'failed install dies');
    like($@, qr/cpanm failed/, 'failure message');
    ok(-e "$p/local/marker", 'old local survives failure');
    ok(!-e "$p/local.tmp", 'tmp cleaned after failure');
}

{
    local $DIST_PATH = 'X/XX/XXX/Try-Tiny-0.31.tar.gz';
    ok(!eval { PerlLock->new(root => $p, runner => fake_runner([]))->install; 1 }, 'pathname mismatch dies');
    like($@, qr/pathname mismatch/, 'mismatch message');
    ok(-e "$p/local/marker", 'old local survives mismatch');

    @calls = ();
    PerlLock->new(root => $p, runner => fake_runner(\@calls))->install(update => 1);
    unlike(join(' ', @{ $calls[0] }), qr/--mirror-index/, 'update ignores lock');
    like(slurp("$p/perl.lock"), qr{X/XX/XXX/Try-Tiny}, 'update rewrites lock');
}

{
    open my $lf, '>>', "$p/.perllock.lock" or die;
    flock($lf, LOCK_EX | LOCK_NB) or die;
    ok(!eval { PerlLock->new(root => $p, runner => fake_runner([]))->install; 1 }, 'concurrent run refused');
    like($@, qr/another perllock/, 'lock message');
}

my $empty = project();
ok(!eval { PerlLock->new(root => $empty, runner => fake_runner([]))->install; 1 }, 'no cpanfile or lock dies');
like($@, qr/no cpanfile/, 'no cpanfile message');

{
    my $q = project(cpanfile => 1);
    my $err = '';
    open my $e, '>', \$err;
    my $cli = PerlLock::CLI->new(cwd => $q, err => $e, runner => sub { 256 });
    is($cli->run('install'), 1, 'CLI install failure exit code');
    like($err, qr/cpanm failed/, 'CLI install failure message');
}

done_testing;

use strict;
use warnings;
use Test::More;
use lib 'lib';
use File::Temp qw(tempdir);
use PerlLock::Lock;
use PerlLock::Outdated;
use PerlLock::CLI;

sub spew { open my $f, '>', $_[0] or die "$_[0]: $!"; print {$f} $_[1]; close $f }

my $p = tempdir(CLEANUP => 1);
spew("$p/cpanfile", "requires 'Try::Tiny';\n");
PerlLock::Lock->write_lock("$p/perl.lock", {
    'Try-Tiny-0.30'  => { pathname => 'E/ET/ETHER/Try-Tiny-0.30.tar.gz',  version => '0.30', provides => { 'Try::Tiny'  => '0.30' } },
    'JSON-PP-4.16'   => { pathname => 'M/MA/MAKAMAKA/JSON-PP-4.16.tar.gz', version => '4.16', provides => { 'JSON::PP'   => '4.16' } },
    'Dev-Ahead-2.0'  => { pathname => 'A/AB/ABC/Dev-Ahead-2.0.tar.gz',     version => '2.0',  provides => { 'Dev::Ahead' => '2.0' } },
    'Gone-1.0'       => { pathname => 'G/GO/GONE/Gone-1.0.tar.gz',         version => '1.0',  provides => { 'Gone'       => '1.0' } },
});

my %answers = (
    'Try::Tiny'  => "--> Working on Try::Tiny\nFetching http://example/x ... OK\nETHER/Try-Tiny-0.31.tar.gz\n",
    'JSON::PP'   => "MAKAMAKA/JSON-PP-4.16.tar.gz\n",
    'Dev::Ahead' => "ABC/Dev-Ahead-1.0.tar.gz\n",
);
my @calls;
my $capture = sub { push @calls, [@_]; return $answers{ $_[2] } // '' };

my $r = PerlLock::Outdated->run(root => $p, capture => $capture);
is(scalar @{ $r->{outdated} }, 1, 'one outdated distribution');
my $d = $r->{outdated}[0];
is($d->{dist}, 'Try-Tiny', 'dist base name');
is($d->{locked}, '0.30', 'locked version');
is($d->{latest}, '0.31', 'latest version');
is_deeply($r->{unknown}, ['Gone-1.0'], 'unknown lookup reported');
is($calls[0][0], 'cpanm', 'uses cpanm');
is($calls[0][1], '--info', 'uses --info');
is(scalar @calls, 4, 'one lookup per distribution');

my $bare = tempdir(CLEANUP => 1);
ok(!eval { PerlLock::Outdated->run(root => $bare, capture => $capture); 1 }, 'no lock dies');
like($@, qr/perl\.lock not found/, 'no lock message');

is(PerlLock::Outdated::_version_of('ETHER/Try-Tiny-0.31.tar.gz'), '0.31', 'version parse');
is(PerlLock::Outdated::_version_of('X/Foo-v1.2.3.tar.gz'), 'v1.2.3', 'v-string version parse');
is(PerlLock::Outdated::_short('E/ET/ETHER/Try-Tiny-0.30.tar.gz'), 'ETHER/Try-Tiny-0.30.tar.gz', 'short path');

{
    my ($out, $err) = ('', '');
    open my $o, '>', \$out; open my $e, '>', \$err;
    my $cli = PerlLock::CLI->new(cwd => $p, out => $o, err => $e, capture => $capture);
    is($cli->run('outdated'), 0, 'CLI outdated exits 0');
    like($out, qr/Try-Tiny\s+0\.30 -> 0\.31/, 'CLI prints the upgrade');
    like($out, qr/could not look up Gone-1\.0/, 'CLI prints unknown note');
    is($cli->run('outdated', '--fail'), 1, '--fail exits 1 when outdated');
}
{
    my ($out, $err) = ('', '');
    open my $o, '>', \$out; open my $e, '>', \$err;
    my $cli = PerlLock::CLI->new(cwd => $p, out => $o, err => $e, capture => sub { '' });
    is($cli->run('outdated', '--fail'), 0, '--fail exits 0 when nothing is outdated');
    like($out, qr/all dependencies are up to date/, 'up to date message');
}

done_testing;

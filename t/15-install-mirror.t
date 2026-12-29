use strict;
use warnings;
use Test::More;
use lib 'lib';
use File::Spec;
use PerlLock::Install;

my $I = 'PerlLock::Install';

is($I->mirror_url(undef), $PerlLock::Install::DEFAULT_MIRROR, 'default mirror');
is($I->mirror_url(''), $PerlLock::Install::DEFAULT_MIRROR, 'empty means default');
is($I->mirror_url('https://example.com/cpan/'), 'https://example.com/cpan/', 'URL unchanged');
is($I->mirror_url('file:///srv/mirror'), 'file:///srv/mirror', 'file URL unchanged');
is($I->mirror_url('/srv/mirror'), '/srv/mirror', 'absolute path unchanged');
is($I->mirror_url('vendor/cache'), File::Spec->rel2abs('vendor/cache'), 'relative path made absolute');

my @cmd = $I->cpanm_command(local => 'l', index => 'i', targets => ['Foo'], mirror => 'vendor/cache');
my %at = map { $cmd[$_] => $cmd[$_ + 1] } 0 .. $#cmd - 1;
is($at{'--mirror'}, File::Spec->rel2abs('vendor/cache'), 'cpanm gets an absolute mirror');
ok((grep { $_ eq '--mirror-only' } @cmd), '--mirror-only present');

my $dists = { 'Foo-1.0' => { pathname => 'A/AB/ABC/Foo-1.0.tar.gz', provides => {} } };
ok(!eval { $I->install_locked(dists => $dists, local => 'l', runner => sub { 0 }); 1 }, 'dist without provides refused');
like($@, qr/Foo-1\.0/, 'error names the distribution');

my $ok = { 'Foo-1.0' => { pathname => 'A/AB/ABC/Foo-1.0.tar.gz', provides => { Foo => '1.0' } } };
ok(!eval { $I->install_locked(dists => $ok, local => 'l', runner => sub { 256 }); 1 }, 'failing runner dies');
like($@, qr/exit 1/, 'exit code reported from the return value');
ok($I->install_locked(dists => $ok, local => 'l', runner => sub { 0 }), 'passing runner succeeds');

done_testing;

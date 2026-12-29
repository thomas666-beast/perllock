use strict;
use warnings;
use Test::More;
use lib 'lib';
use File::Temp qw(tempdir);
use PerlLock::Install;

my $dists = {
    'JSON-PP-4.16' => {
        pathname => 'M/MA/MAKAMAKA/JSON-PP-4.16.tar.gz', version => '4.16',
        provides => { 'JSON::PP' => '4.16', 'JSON::PP::Boolean' => '4.16' },
    },
    'Try-Tiny-0.31' => {
        pathname => 'E/ET/ETHER/Try-Tiny-0.31.tar.gz', version => '0.31',
        provides => { 'Try::Tiny' => '0.31' },
    },
    'No-Version-1' => {
        pathname => 'A/AB/ABC/No-Version-1.tar.gz', version => undef,
        provides => { 'No::Version' => undef },
    },
};

my $idx = PerlLock::Install->build_index($dists);
like($idx, qr/\AFile: 02packages\.details\.txt\n/, 'header first');
like($idx, qr{^JSON::PP\s+4\.16\s+M/MA/MAKAMAKA/JSON-PP-4\.16\.tar\.gz$}m, 'module line');
like($idx, qr{^No::Version\s+undef\s+A/AB/ABC/No-Version-1\.tar\.gz$}m, 'undef version');

my ($body) = $idx =~ /\n\n(.*)\z/s;
my @mods = map { (split ' ')[0] } split /\n/, $body;
is(join(',', @mods), 'JSON::PP,JSON::PP::Boolean,No::Version,Try::Tiny', 'sorted modules');

my $dup = PerlLock::Install->build_index({
    'A-1' => { pathname => 'X/XX/XXX/A-1.tar.gz', provides => { 'Dup::Mod' => '1' } },
    'B-2' => { pathname => 'X/XX/XXX/B-2.tar.gz', provides => { 'Dup::Mod' => '2' } },
});
like($dup, qr{Dup::Mod\s+1\s+X/XX/XXX/A-1\.tar\.gz}, 'first dist wins on duplicate');
unlike($dup, qr{B-2}, 'second duplicate skipped');

is(PerlLock::Install->main_module('JSON-PP-4.16', $dists->{'JSON-PP-4.16'}), 'JSON::PP', 'main module from dist name');
is(PerlLock::Install->main_module('No-Version-1', $dists->{'No-Version-1'}), 'No::Version', 'main module without version');
is(PerlLock::Install->main_module('Odd-Name-2.0', { provides => { 'Zed' => 1, 'Alpha' => 1 } }), 'Alpha', 'fallback to first provided');

my @cmd = PerlLock::Install->cpanm_command(local => '/x/local', index => '/i/idx', targets => ['A', 'B']);
is($cmd[0], 'cpanm', 'default binary');
my $joined = join(' ', @cmd);
like($joined, qr{-L /x/local}, 'local lib');
like($joined, qr{--mirror-only --mirror-index /i/idx}, 'strict index');
unlike($joined, qr/--cascade-search/, 'no fallback');
is(join(',', @cmd[-2, -1]), 'A,B', 'targets last');
ok(!eval { PerlLock::Install->cpanm_command(local => '/x', index => '/i'); 1 }, 'targets required');

my $tmp = tempdir(CLEANUP => 1);
PerlLock::Install->write_index("$tmp/idx", $dists);
ok(-s "$tmp/idx", 'index file written');

done_testing;

use strict;
use warnings;
use Test::More;
use lib 'lib';
use PerlLock::CPANfile;

my $cf = PerlLock::CPANfile->parse_string(<<'CPAN', 'cpanfile');
requires 'perl', '5.008001';
requires 'JSON::PP', '2.0';
recommends 'Foo::Bar';
on test => sub { requires 'Test::More', '0.98'; };
on develop => sub { suggests 'Perl::Critic'; };
feature 'sqlite', 'SQLite support' => sub { requires 'DBD::SQLite', '1.0'; };
CPAN

is_deeply $cf->requirements,
    { perl => '5.008001', 'JSON::PP' => '2.0' }, 'runtime requires';

is_deeply $cf->requirements(relationships => ['recommends']),
    { 'Foo::Bar' => 0 }, 'recommends defaults version to 0';

is_deeply $cf->requirements(phases => [qw(runtime test)]),
    { perl => '5.008001', 'JSON::PP' => '2.0', 'Test::More' => '0.98' },
    'runtime + test';

is_deeply $cf->requirements(phases => ['develop'], relationships => ['suggests']),
    { 'Perl::Critic' => 0 }, 'develop suggests';

is_deeply [ $cf->features ], ['sqlite'], 'feature listed';
is_deeply $cf->requirements(feature => 'sqlite'),
    { 'DBD::SQLite' => '1.0' }, 'feature requirements';

ok !eval { PerlLock::CPANfile->parse_string('requires(', 'bad'); 1 }, 'syntax error dies';
like $@, qr/Failed to parse bad/, 'error message names the file';

done_testing;

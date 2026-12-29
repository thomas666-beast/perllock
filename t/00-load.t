use strict;
use warnings;
use Test::More tests => 3;
use lib 'lib';

use_ok('PerlLock');
my $p = PerlLock->new(root => '/tmp');
isa_ok($p, 'PerlLock');
is($p->root, '/tmp', 'root accessor');

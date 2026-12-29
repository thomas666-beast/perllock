package PerlLock;
use strict;
use warnings;

our $VERSION = '0.001';

sub new {
    my ($class, %args) = @_;
    my $root = defined $args{root} ? $args{root} : '.';
    return bless { root => $root }, $class;
}

sub root { $_[0]{root} }

1;

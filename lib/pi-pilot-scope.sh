# shellcheck shell=bash
# pi-pilot scope library: compares the files a worker changed with the lists of its task.
# Sourced by bin/pi-pilot. Needs git and perl. bash 3.2-compatible.

# The perl code both functions share. changed(): every file that differs from the base commit, new
# and deleted ones included, and both names of a renamed one. states(): a hash for each of them.
# shellcheck disable=SC2016 # perl variables
SCOPE_PERL='
  use strict; use warnings;
  sub git { # worktree, arguments: NUL-separated output
    my ($wt, @args) = @_;
    open(my $out, "-|", "git", "--no-optional-locks", "-C", $wt, @args) or die "cannot run git\n";
    local $/ = "\0";
    my @names = <$out>;
    close($out) or die "git $args[0] failed\n";
    chomp @names;
    return @names;
  }
  sub changed {
    my ($wt, $base) = @_;
    my %seen;
    return grep { !$seen{$_}++ } git($wt, "diff", "--name-only", "--no-renames", "-z", $base, "--"),
      git($wt, "ls-files", "--others", "--exclude-standard", "-z");
  }
  sub states {
    my ($wt, @names) = @_;
    my (%state, @files);
    for my $name (@names) {
      my $path = "$wt/$name";
      if (-l $path) { $state{$name} = "link:" . readlink($path) }
      elsif (-f _)  { $state{$name} = (-x _ ? "x:" : "-:"); push @files, $name }
      else          { $state{$name} = -e _ ? "other" : "gone" }
    }
    while (my @some = splice(@files, 0, 200)) {
      open(my $out, "-|", "git", "-C", $wt, "hash-object", "--no-filters", "--", @some) or die "cannot run git\n";
      for my $name (@some) { my $hash = <$out>; $state{$name} .= $hash // ""; chomp $state{$name} }
      close($out) or die "git hash-object failed\n";
    }
    return %state;
  }
'

# scope_start <worktree> <base sha> <last report>: the state of the work that is already there when a
# turn starts, for scope_check. Files that the last turn reported are left out, so they are
# reported again until they are undone, committed or allowed.
scope_start() {
  perl -e "$SCOPE_PERL"'
    my ($wt, $base, $report) = @ARGV;
    my %bad;
    if (open(my $in, "<", $report)) { while (<$in>) { chomp; my (undef, $name) = split /\t/; $bad{$name // ""} = 1 } }
    my %state = states($wt, changed($wt, $base));
    for my $name (sort keys %state) {
      (my $shown = $name) =~ s/[\t\r\n]/?/g;
      print "$state{$name}\0$name\0" unless $bad{$shown};
    }' "$@"
}

# scope_check <worktree> <base sha> <file of scope_start> <task file>...: the task files go from the
# newest turn to the oldest, and the first one with a list counts. Prints one line per problem:
#   outside<TAB>file             not in "Allowed files"
#   forbidden<TAB>file<TAB>path  in "Forbidden files", also when it is allowed
#   unread<TAB>                  "Allowed files" is there, but no path could be read from it
# Returns non-zero when the files could not be compared.
#
# Only the paths at the start of a list item count: `a.ts`, `b/**` (create) and `c.ts`. What comes
# after other text is an explanation. "None" means no file. A path also covers what is inside it;
# `*` and `?` stay in one folder, `**` does not, and {a,b} means one of them.
scope_check() {
  perl -e "$SCOPE_PERL"'
    sub items { # file, title: undef without the section, or its paths
      my ($file, $title) = @_;
      open(my $in, "<", $file) or return undef;
      my ($found, $inside, $fence, @paths) = (0, 0, 0);
      while (my $line = <$in>) {
        $fence = !$fence if $line =~ /^\s*(?:```|~~~)/;
        next if $fence;
        if ($line =~ /^#{1,6}\s+(.*)/) { $inside = lc($1) =~ /^\Q$title\E\b/; $found ||= $inside; next }
        next unless $inside;
        if ($line =~ /^[\s*_`+-]*(?:none|nothing)\b/i) { push @paths, undef; next }
        next unless $line =~ /^\s*(?:[-*+]|\d+[.)])\s+(.*)/;
        my $text = $1;
        # "Everything in `src/` except `src/a.ts`" is not a path. What is not allowed is
        # reported anyway.
        next if $title eq "forbidden files"
          && $text =~ /\b(?:except|other than|apart from|besides|unless|but|only|else|rest|remaining)\b/i;
        $text =~ s/^\[[ xX]\]\s+//;
        while ($text =~ s/^[\s*_]*`([^`]+)`[*_]*// || $text =~ s/^\s*((?:\{[^{}\s]*\}|[^\s,;`(){}])+)//) {
          my ($path, $match) = ("$1", $&);
          last if $match !~ /`/ && $path !~ m{/|\.\w+$}; # a word, not a path
          $path =~ s{^\./}{}; $path =~ s{/+$}{};
          push @paths, $path if length $path;
          $text =~ s/^\s*\([^)]*\)//;
          $text =~ s/^\s*(?:,\s*and\b|,|;|&|\+|->|\xe2\x86\x92|and\b|or\b)// or last;
        }
      }
      return $found ? \@paths : undef;
    }
    sub pattern { # path of a list: regular expression
      my ($path) = @_;
      my $re = "";
      while (length $path) {
        if    ($path =~ s{^\*\*/}{}) { $re .= "(?:.*/)?" }
        elsif ($path =~ s/^\*\*//)   { $re .= ".*" }
        elsif ($path =~ s/^\*//)     { $re .= "[^/]*" }
        elsif ($path =~ s/^\?//)     { $re .= "[^/]" }
        elsif ($path =~ s/^\{([^{}]*,[^{}]*)\}//) { my @some = split(/,/, $1, -1); $re .= "(?:" . join("|", map { pattern($_) } @some) . ")" }
        else  { $path =~ s/^(.)//s; $re .= quotemeta $1 }
      }
      return $re;
    }
    sub inside { my $re = pattern($_[0]); return qr{^$re(?:/.*)?$}s }

    my ($wt, $base, $start, @tasks) = @ARGV;
    my ($allowed, $forbidden);
    for my $file (@tasks) {
      ($allowed, $forbidden) = (items($file, "allowed files"), items($file, "forbidden files"));
      last if $allowed || $forbidden;
    }
    exit 0 unless $allowed || $forbidden;
    if ($allowed && !@$allowed) { print "unread\t\n"; $allowed = undef }
    my @yes = map { inside($_) } grep { defined } @{ $allowed || [] };
    my @no  = map { [$_, inside($_)] } grep { defined } @{ $forbidden || [] };

    my %before;
    if (open(my $in, "<", $start)) {
      local $/ = "\0";
      while (defined(my $state = <$in>)) { my $name = <$in>; chomp($state, $name); $before{$name} = $state }
    }
    my %state = states($wt, changed($wt, $base));
    for my $name (sort keys %state) {
      next if defined $before{$name} && $before{$name} eq $state{$name};
      (my $shown = $name) =~ s/[\t\r\n]/?/g;
      my ($hit) = grep { $name =~ $_->[1] } @no;
      if ($hit) { print "forbidden\t$shown\t$hit->[0]\n" }
      elsif ($allowed && !grep { $name =~ $_ } @yes) { print "outside\t$shown\n" }
    }' "$@"
}

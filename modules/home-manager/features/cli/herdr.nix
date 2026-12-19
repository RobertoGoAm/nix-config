# hnei, as in nvim

# Herdr moves between panes on vim's =h j k l=, after the prefix (=ctrl+b=) and
# in navigate mode. They get the three swaps nvim has on this Colemak board:
# down, up and right go to =n e i=, and what the prefix had on =n= and =e=
# (next tab, edit the scrollback) moves to the =j= and =k= they freed. Nothing
# held =prefix+i=. Every other binding keeps Herdr's own letter, capitals
# included, so =prefix+shift+n= still makes a new workspace.

{
  config,
  lib,
  pkgs,
  ...
}:
let
  herdr = config.programs.herdr.package;

  # Claude's sessions come back after a restart

  # =herdr integration install claude= writes a hook script into the Claude
  # config directory and adds a SessionStart hook that runs it, which tells
  # Herdr each pane's Claude session so it can resume them after the server or
  # the machine restarts. Claude's settings.json is declared here and rewritten
  # on every switch, so the integration is declared instead of installed by
  # hand: the script is generated at build time by the packaged Herdr itself, so
  # it always matches the version, and the hook is the exact one Herdr would
  # add, so =herdr integration status= reports it installed. The script exits at
  # once outside a Herdr pane, so Claude sessions elsewhere, Orca's included,
  # run it for nothing.

  claudeIntegration = pkgs.runCommand "herdr-claude-integration" { } ''
    mkdir -p claude home/.config
    printf '{}\n' > claude/settings.json
    HOME=$PWD/home XDG_CONFIG_HOME=$PWD/home/.config CLAUDE_CONFIG_DIR=$PWD/claude \
      ${lib.getExe herdr} integration install claude > /dev/null
    install -m 755 claude/hooks/herdr-agent-state.sh $out
  '';
in
{
  programs.herdr = {
    enable = true;
    mutableSettings = true;
    settings.keys = {
      focus_pane_down = "prefix+n";
      focus_pane_up = "prefix+e";
      focus_pane_right = "prefix+i";
      next_tab = "prefix+j";
      edit_scrollback = "prefix+k";
      navigate_pane_down = "n";
      navigate_pane_up = "e";
      navigate_pane_right = "i";
    };
  };

  home.file.".claude/hooks/herdr-agent-state.sh".source = claudeIntegration;

  programs.claude-code.settings.hooks.SessionStart = [
    {
      matcher = "^(startup|resume|clear|compact|fork)$";
      hooks = [
        {
          type = "command";
          command = "bash '${config.home.homeDirectory}/.claude/hooks/herdr-agent-state.sh' session";
          timeout = 10;
        }
      ];
    }
  ];

  # Agents that run inside Herdr can drive it

  # Herdr ships a skill that teaches a coding agent to split panes, run commands
  # without stealing focus, read another pane's output and wait on other agents.
  # It comes from Herdr's own source and only applies inside a Herdr pane
  # (=HERDR_ENV=1=), so it is installed beside tuicr's rather than left to
  # =npx skills add=.

  home.file.".claude/skills/herdr".source = "${herdr.src}/skills/herdr";

  # The TUI's agent panel in attention order

  # The sidebar lists agents by space unless told otherwise. Priority order puts
  # the ones that need you on top, then the ones that finished while nobody was
  # looking, so =prefix+o= (open the notification target) and a glance at the top
  # row are enough to find the next agent to answer.

  programs.herdr.settings.ui.agent_panel_sort = "priority";

  # Herdr desktop: an agents list that says what needs you

  # The desktop app (the =herdr-app= cask in =macos/prometheus/casks.org=) keeps
  # its own JSON settings in =~/.config/herdr-app= and draws its sidebar from
  # mods, small JavaScript panels in =mods/<name>/=. Its shipped =agents= mod is
  # replaced on every start, so the changes live in a copy, =agents-plus=, beside
  # this module in =herdr-app/agents-plus=:

  # - Filters above the list, each with a count of the agents it would show:
  #   All; Active (working, needing you, changed state since the start of the
  #   workday before this one, or with a request whose CI is running or failing,
  #   so broken builds stay in view: an agent stays until the end of the next
  #   workday after its last change, which keeps Thursday's agents through
  #   Friday and Friday's, or the weekend's, through Monday; it drops out only
  #   once a whole workday passes without it); Needs you (blocked, or finished unseen); Review (agents with a pull
  #   or merge request still waiting for a review: open and not yet approved; a
  #   review tab with no request behind it, such as a diff or a list, does not
  #   count). Pinned agents stay first but are filtered like the rest.
  # - A hide button on a hovered row, beside the pin: a hidden agent leaves every
  #   filter but All, where its row is dimmed and the same button shows it again.
  #   It comes back by itself once it starts working or asks for something after
  #   being hidden; a turn that only finishes keeps it hidden. The marks live in
  #   the shared key =agents.hidden=, and ones older than a month are dropped.
  # - Claude sessions pause rather than vanish. Each one names its session and
  #   folder on its terminal at start (=claude.session= and =claude.cwd=, set by
  #   a SessionStart hook in =claude.org=), and one that ends, by =/exit=, a
  #   crash or a closed tab, stays in the list as a paused row (⏸) until resumed
  #   or forgotten: in its space's group like any agent, idle since it paused, so
  #   All always lists it and Active as long as an idle agent, and never Needs
  #   you or Review. A click reopens it with =claude --resume= in a new tab of its
  #   space, in its folder, history and all; the × on a hovered paused row only
  #   forgets it, as the transcript stays in =~/.claude=. A hovered Claude row
  #   has a pause button, and the ⏸ beside the sort button pauses every idle or
  #   done one not in front, after a second click: each ends its process, freeing
  #   its memory, and stays as a paused row. A session counts as ended once a new
  #   one takes its terminal, or it has been missing from the agents for 20
  #   seconds, so a slow start is not an ending; a machine that isn't connected
  #   keeps its sessions as they were. The shared keys are =agents.claude= (the
  #   live ones, by terminal) and =agents.paused=.
  # - A PR pill on every agent with a pull or merge request: the one the tuicr
  #   review hook in =tuicr.org= labels the agent's terminal with when it opens
  #   one, else the one for the branch the agent's folder is on, looked up with
  #   =gh pr view= or =glab mr view= on its machine every five minutes (=main= and
  #   =master= are skipped). It reads =#135 · CI ✓= (or =CI ✗=, a spinner while
  #   running, =no CI=), with =approved= once the request is, polled every minute
  #   with =gh pr view= or =glab mr view= on the agent's own machine. Once the
  #   request is merged or closed its labels are taken off the agent's terminal,
  #   so it leaves the list by itself. Clicking it shows the request
  #   in its space's MRs tab (=mr-review.org=), selected and with the keyboard,
  #   the agents mod telling the tab which one through the shared key
  #   =mrs.open=. A request on another repository than the space's (the hook's
  #   =review.folder=) goes to that repository's own =MRs · <name>= tab, and a
  #   space without the tab gets one; a review an older hook opened in tuicr is
  #   still shown while its tab is open.
  # - A search box under the filters, narrowing whichever filter is on (and its
  #   counts) to the agents whose space, tab, session title, program, pull
  #   request (=#123=, =!45=, its URL) or CI state (=ci:fail=) match every word
  #   typed; a word also matches its letters in order, so =fxlg= finds "fix
  #   login". Enter focuses the first agent left, Escape clears it.
  # - The Dock badge counts the agents waiting on you.
  # - A tab nobody named whose terminal runs an editor (Neovim, Vim, Helix or
  #   Emacs) is named after the editor, the project it is open in and its branch,
  #   =Neovim · project · branch= (no branch on main or master), so =nvim .= in a
  #   checkout reads as that in the tab bar and the picker. The name follows the branch
  #   while it is still the one given here; a tab someone renamed is left alone,
  #   and so is the home folder. A review tab nobody named takes the title the
  #   review hook gave the agent (=#140 · title=): on another machine the hook
  #   has no app to name it, so it arrives numbered.
  # - "Grouped by space" groups by project: spaces of the same repository (as the
  #   spaces sidebar finds it, which publishes each space's project as
  #   =space.projects=) or, outside a repository, of the same name, on the same
  #   machine, share one group, so a checkout and a session started in the home
  #   folder for it read as one. Groups and rows follow the sidebar's order of
  #   spaces and tabs, and a row in a space named otherwise than its project (a
  #   worktree) starts with that space's name.
  # - "Most recent first" lists agents by when each last changed state, newest
  #   on top, without sections: each row names its space and shows its state, as
  #   under priority. Pinned agents stay above, as in the other sorts.
  # - A macOS notification when an agent starts needing you, or finishes while
  #   you aren't looking at it. Herdr itself only draws a note inside its window
  #   and plays a sound, which a hidden window or another space never shows. The
  #   mod runs on this Mac, so agents on vulcan notify here too. Clicking the
  #   notification brings Herdr forward on that agent. They go through
  #   =terminal-notifier=, the first time after macOS asks to allow it.
  # - Three commands for keys: =agents-plus.attention= focuses the next agent
  #   that needs you (blocked before finished, longest waiting first, cycling on
  #   each press), =agents-plus.filter= cycles the filters, and
  #   =agents-plus.review= brings up the focused agent's review, and
  #   =agents-plus.search= puts the cursor in the search box.

  # Linked file by file, not as one store path: Herdr writes =jsconfig.json= and
  # type files into every mod folder, so the folder itself has to stay writable.

  home.file.".config/herdr-app/mods/agents-plus" = {
    source = ./herdr-app/agents-plus;
    recursive = true;
  };

  home.packages = lib.optional pkgs.stdenv.hostPlatform.isDarwin pkgs.terminal-notifier;

  # A picker that names sessions, not programs

  # The shipped picker (=cmd-p=) labels a tab nobody named with its agent's
  # program, so every Claude tab reads "Claude Code". =picker-plus= is a copy that
  # labels it with the agents' own terminal titles -- Claude's session title --
  # falling back to the tab's name, and matches what is typed against those titles
  # and the agents' pull request numbers too. Matches are ranked: a tab whose own
  # title starts with what was typed (=135= finds =#135 Fix login=), then one
  # with it at a word, then anywhere in the title, then a tab that only matches
  # through its agent's details, such as the agent that opened that request, and
  # last a tab whose title, name and space hold the typed letters in order
  # (=mrss= finds =MRs · singularity=). The current space's tabs rank one step
  # higher. It opens on the tab before the current one, which the Agents sidebar
  # keeps in the shared key =tabs.recent=, so =cmd-p= then Enter goes back and
  # forth between two tabs like vim's alternate buffer. A tab someone named keeps its name; one named after its own program,
  # which is what Herdr's agent menu does when it starts one, counts as unnamed. A
  # tab with no agent, which Herdr calls by its number, is labelled from its
  # terminal instead: the title the program set, else the program and its folder
  # (=zsh · nix-config=).

  home.file.".config/herdr-app/mods/picker-plus" = {
    source = ./herdr-app/picker-plus;
    recursive = true;
  };

  # A leader key, as in Emacs

  # =cmd-;= opens =leader=, a which-key panel that takes the keyboard the way
  # normal mode does: every key is a command or a group, Backspace goes up a
  # level, Escape or =cmd-;= again leaves. Esc alone stays with the terminal,
  # where Claude and vim need it. The tree follows the Emacs leader in
  # =development/emacs/plugins/keybinds=, so the same letters mean the same
  # things: =a= ai and agents (next needing you, filter, search, =R= review, =m=
  # model and =E= effort of the focused Claude, sent to it as =/model= and
  # =/effort=), =b b= find, =j= jump, =m= music (=m m=, =m n=, =m p= as in Emacs, through
  # =spotify-ctl=; =m l= smudge's playlists in a tab; =m o= the Spotify app), =i= inbox (mu4e through =emacsclient=), =o t=
  # telega (in its Herdr tab, as above; =o T= the app), =k= the space's Jira board and =K=
  # the ticket its branch names (=jira.org=), and Space for the command palette; =t= tabs, =s= spaces and =w=
  # panes add Herdr's own, moving on =h n e i= like nvim on this Colemak board.

  # =j= jumps: every agent, tab and pane of the shown tab gets a two-letter code
  # from the Colemak home row (=ar=, =as=, …); typing it goes there. Herdr does
  # not tell mods where panes sit on screen, so the codes are listed in the
  # panel and drawn on the agents list's rows rather than over each pane.

  home.file.".config/herdr-app/mods/leader" = {
    source = ./herdr-app/leader;
    recursive = true;
  };

  # A bottom bar with the model, the music and the inboxes

  # =toolbar= is a status bar along the bottom of the work area, where Herdr's
  # own layout no longer has one, and shows on the left what Herdr's
  # =workspace-status= bar did (machine, branch, how many agents, how many need
  # you). On the right:

  # - For the focused Claude, whether it shows as chat or terminal (a chat pane
  #   counts as its agent), as a chip that switches between them, then its
  #   account, model and effort. The account comes from the
  #   login folder its session runs from (=~/.claude=, =~/.claude-work=), checked
  #   with =claude auth status= on the agent's machine every ten minutes, and reads
  #   =Personal · Max= or =<organisation> · Team=; a personal folder signed into
  #   an organisation shows red with how to fix it. Model and effort are what Claude
  #   last handed its status line, which the status line command keeps per
  #   terminal (=claude.org=) and which changes on =/model= and =/effort=; a
  #   session started before that command falls back to the status line drawn on
  #   the screen, effort as =default= when it leaves it out. Clicking either opens
  #   the leader on that group.
  #   Beside the account, how much of its limits is used and when the week
  #   starts over: =◷ 5h 23% · wk 41% ↻2d 15h=, amber from 70% and red from 90%.
  #   The five-hour window adds its own countdown once it is half used, the
  #   tooltip gives both resets as a day and time, and clicking opens the usage
  #   page. Claude Code hands those figures only to the status line, which keeps
  #   them in the account's =usage.json= (=claude.org=), so the chip reads that
  #   file on the agent's machine, and a window whose reset has passed since the
  #   file was written shows as empty rather than as its old figure.
  #   After it, the free limit resets the account still holds, such as a model
  #   launch's Fable reset: =⟲ 2 Fable resets=, green while one can be spent now.
  #   The tooltip lists each grant, how many it has left, until when, and that
  #   =/limit-reset= in Claude spends one. Claude Code does not hand those to the
  #   status line, so =claude-limit-resets= (=claude.org=) asks for them every
  #   fifteen minutes and keeps them in the account's =limit-resets.json=, which
  #   the chip reads like =usage.json=; with none left, or no file, there is no
  #   chip.
  # - Spotify: previous, play or pause, next, and what is playing, through
  #   =spotify-ctl= (=pkgs/spotify-ctl.py=), the Web API client the Emacs mode
  #   line and the menu bar read. It reaches whichever Connect device is active,
  #   normally the headless librespot one Emacs plays on, so it works with
  #   Spotify.app closed and never starts it. Clicking the track opens smudge's
  #   playlists in a Herdr tab (a terminal frame of the Emacs daemon), where
  #   search and device selection are smudge's own keys.
  # - Unread mail, counted by =mu= every minute with the query the Emacs mode
  #   line uses (=flag:unread=), so the two agree; clicking opens Mail. The
  #   leader's =i i= still opens mu4e.
  # - Telegram's unread unmuted chats, read from telega in the Emacs daemon (the
  #   number the Emacs mode line shows); clicking opens telega in a Herdr tab, a
  #   terminal frame of the same daemon (=emacsclient -t=), or brings that tab back
  #   if it is open. With no telega running it falls back to Telegram.app: its
  #   Dock badge while it runs, a bare icon while closed, and a click opens it.

  home.file.".config/herdr-app/mods/toolbar" = {
    source = ./herdr-app/toolbar;
    recursive = true;
  };

  # Spaces grouped by project, with the name kept and the branch given up

  # =spaces-plus= is a copy of Herdr's =spaces= list with three changes:

  # - Spaces of the same git repository nest under one project row: its name, how
  #   many spaces it has, the most urgent agent state among them, and a fold.
  #   Herdr only nested worktrees under their main checkout; this takes in every
  #   space of the repo, a second session in the same checkout included. Under a
  #   project each space reads as its session: the name someone gave it, else its
  #   agent's title, else its branch.
  # - Herdr puts a space's name and its git tail (repo, branch, ahead and behind)
  #   on one row and shrinks both in proportion when it is too narrow, so a long
  #   branch takes the name down with it. Here the name keeps its width, up to 170
  #   points, and the branch is what truncates.
  # - Its =+= buttons open the launcher below instead of an empty space.

  home.file.".config/herdr-app/mods/spaces-plus" = {
    source = ./herdr-app/spaces-plus;
    recursive = true;
  };

  # Requests and CI beside the agents

  # =requests= is a third sidebar panel, under the agents. It lists the open pull
  # and merge requests of every repository a space is open in (its main
  # checkout, from the map =spaces-plus= publishes as =space.repos=, so worktrees
  # and second sessions count once), asking =gh= or =glab= on the repository's
  # own machine once a minute:

  # - Requests, per repository: CI state, number (in the accent colour when it is
  #   yours), title, =review= when you are asked to review it, =✓= once
  #   approved; drafts are dimmed, and the branches and author are in the
  #   tooltip. Stacked requests nest in merge order, each under the one whose
  #   branch it targets, so a chain reads from its base up. Clicking one shows it
  #   in its repository's MRs tab, opening one in the Global space when no space
  #   has it; one on another machine with no checkout here opens in the browser.
  # - CI, per repository: the latest pipeline or workflow run of the default
  #   branch and of every request's branch, with how long ago it ran and, when it
  #   failed, the failing jobs' names. Clicking a failure opens the first failed
  #   job's log (=gh run view --job … --log-failed= or =glab ci trace=) in a
  #   Global tab; anything else opens the pipeline in the browser.
  # - A notification when someone asks you to review a request, when a pipeline
  #   of a request of yours fails, or when the default branch's does; nothing on
  #   the first look after a start, so a restart does not replay them.

  # Hovering a row offers Claude for it:

  # - =review= on a request starts Claude on the repository in a Global tab
  #   named =Review !624=, asked to =Revisa la MR !624 (url)= on GitLab, so it
  #   takes whichever house review skill fits the repository (PHP, spec or
  #   frontend), or =/code-review 140= on GitHub.
  # - =fix= on a failed pipeline starts Claude in the branch's worktree, in the
  #   space open on it or a new one there, with the failed jobs and the command
  #   that prints each log, asked to find the cause, fix it, run the checks, and
  #   leave the change uncommitted. The worktree is the one =git worktree list=
  #   has the branch in; with none, one is made at =<repo>-worktrees/<branch
  #   without its prefix>=, the layout the other worktrees here already use. A
  #   failure on the default branch goes to a new =fix/<branch>-ci-<date>= branch
  #   from the remote's head instead, as nobody fixes the default branch on it
  #   directly.

  # A repository on another machine runs its tuicr and logs there, over
  # =ssh -t <machine>= from the Global tab; its review and fix sessions open in
  # spaces on that machine, so Herdr sees them as agents.

  # The Agents and the Requests & CI titles fold their whole panel: the panel
  # shrinks to its title, the panels left open share the room, and unfolding
  # gives back the share it had. Folded, Agents shows how many agents its filter
  # holds. Requests & CI always shows two counts by its title, the open requests
  # and the CI summary: =✗ n= failing in red, else =● n= running, else =✓ n=
  # passing, the same summary that heads the CI section. The size lives in
  # Herdr's per-layout state, so a rebuild that rewrites the layout keeps it;
  # for the panels to shrink that far the layout lowers their =min= to the
  # title's height.

  # The Global space is a space on this computer, in the home folder, that no
  # project owns: =requests= makes it on start when there is none, under the
  # name Global, and =spaces-plus= keeps it first in the list. Closing it is
  # fine; it comes back on the next start.

  home.file.".config/herdr-app/mods/requests" = {
    source = ./herdr-app/requests;
    recursive = true;
  };

  # Claude as a chat

  # =chat= shows a Claude Code agent as a conversation instead of its terminal,
  # the way shepherdr does. Nothing about the agent changes: it keeps running in
  # its terminal, which stays in the tab under the chat pane, zoomed over it, so
  # its status, notifications and the agents list carry on. The chat reads the
  # session's own transcript -- =sessions/<pid>.json= in the account's config folder
  # names the session, and =projects/*/<id>.jsonl= holds it -- on whichever machine
  # the agent runs, and types what is sent into the terminal with =hc send=.

  # Your messages sit on the right in blue (accent) bubbles and Claude's on the
  # left in amber ones, as rendered Markdown, each with its time under it (the
  # date too for older days). Images you pasted show as thumbnails that open
  # full size in Preview: they live in the transcript as base64, so each is
  # decoded once into =data/chat-images= in Herdr's folder (through =hc exec= for
  # an agent on another machine), since Herdr only draws images from there. each tool call is one
  # line, with a spinner until its result comes back, that opens to show its input
  # and output; slash commands show as chips. A question Claude asks (=AskUserQuestion=) is a card: each question with its
  # header and its options as buttons with their descriptions. While it waits,
  # clicking an option per question (and Submit answers for more than one) answers
  # it with the keys Claude's own dialog takes -- each option's number, then 1 to
  # submit -- and the generic needs-you panel stays away; multiple-choice
  # questions and typed answers go to the terminal. Once answered, the chosen
  # options stay lit and the rest dim. A permission prompt (an edit, a command, a folder) is a card too:
  # read from Claude's dialog on its screen -- its title, its question and each
  # numbered option, wrapped lines joined -- with a button per option pressing its
  # number, Esc, and the terminal for anything else; a dialog it cannot read still
  # shows the last lines of the screen. Stopping Claude shows where it happened: a
  # red divider, =⏹ You stopped Claude= with the time (and "during a tool" when
  # it was), and a tool call cut short marked stopped rather than failed. Code blocks in Claude's replies are drawn
  # with the toolkit's own code editor, read-only and highlighted for their
  # language in the theme's colours, under a label naming it; inline code stays
  # with the Markdown view, which has no styling of its own to change. File edits
  # (=Edit=, =MultiEdit=, =Write=, =NotebookEdit=) show as a diff instead: the line
  # with =+added −removed= counts, then the changed lines in the terminal's font,
  # highlighted for the file's language, each added line with a green =+=, edge and
  # tint, each removed one the same in red, the first 24 inline and the rest a
  # click away. While Claude is working a line above
  # the box says so, and a Stop button beside Send presses Esc; the list keeps to
  # its bottom as messages come in and when that line appears, so it never covers
  # the last message; a message sent while it works stays at the end
  # marked Queued until the transcript shows Claude took it (it reads queued
  # messages at its next step), and when Claude's screen offers a key to send it
  # now, a Send now button presses that key; when it needs you, the last lines of its screen (the
  # permission prompt or question) show with buttons for 1, 2, 3, Enter and Esc,
  # and Answer in terminal goes back. Only the last 160 messages are drawn, with
  # the earlier ones a click away.

  # Herdr counts a finished agent as read only once its terminal has been looked
  # at, which the chat hides; so while a chat is on screen (its tab shown, the
  # window in front) it records that its agent was seen, and the agents list
  # treats a finished agent seen in its chat as read: out of Needs you, off the
  # Dock badge, and no notification. Herdr's own status dots still wait for the
  # terminal.

  # A chat whose pane takes the focus, from switching to its tab or any other way,
  # puts the cursor in its message box. Zoom is part of Herdr's per-screen view, which a layout reload or a restart
  # can drop, so a chat pane that has the focus but is not zoomed is zoomed again.
  # The view is remembered per agent: an agent last left in chat opens in chat
  # again when it is focused (from its row, the picker or the attention jump),
  # and one switched back to its terminal stays there.

  # =⌘⇧C= or the leader's =a c= opens it, and the same again goes back. A chat pane's header is =pane-plus=, a copy of Herdr's =sheet-pane= header that names
  # it after its agent. Model and effort stay
  # in the bottom bar.

  home.file.".config/herdr-app/mods/chat" = {
    source = ./herdr-app/chat;
    recursive = true;
  };

  home.file.".config/herdr-app/mods/pane-plus" = {
    source = ./herdr-app/pane-plus;
    recursive = true;
  };

  # A launcher for new sessions

  # =launcher= is a dialog for starting work: pick the machine, the agent
  # (Claude, Codex or a plain shell), its model and effort, and whether it opens
  # as a new space or a tab of this one, then a project. Projects are the ones
  # opened from it before, then zoxide's list on that machine, filtered as you
  # type; a typed path opens that folder, and Browse… (this Mac only) opens the
  # system folder picker. A new space can bring companion tabs, opened behind the
  # agent's: an editor (=nvim .=, which the editor-tab naming then calls =project ·
  # branch=) and the project's open pull requests in =tuicr-prs= (from
  # =tuicr.org=); on this computer also its Notes, MRs (=mr-review.org=), Kanban
  # and Backlog tabs (=jira.org=), all four on by default, and one turned off here
  # is not opened for that space later either. The choices are remembered for next time, and so
  # are the projects, per machine.

  # Claude's models are its aliases (default, Opus, Sonnet, Haiku) and Fable by
  # id, with =--effort= from low to max; Codex's are the default and the
  # =gpt-6-astra= its config names, with =model_reasoning_effort= from low to
  # ultra. The agent starts through the login shell as any Herdr agent does, so
  # =claude= still picks the account by folder.

  # The sidebar's =+= buttons, the picker's new-space rows, the leader's =s c= and
  # =s v=, and =cmd-n= all open it. Tab cycles the agent, =ctrl-m= the model,
  # =ctrl-e= the effort, =ctrl-o= browses.

  home.file.".config/herdr-app/mods/launcher" = {
    source = ./herdr-app/launcher;
    recursive = true;
  };

  # The tab bar's + opens the space's companions too

  # Herdr's =+= beside Files and Changes opens its =new-menu=: a terminal, an
  # agent, a space or a worktree. =new-menu-plus= is that menu with an "Open in
  # this space" section under it: the editor (=nvim .=), Notes, MRs (=mr-review.org=),
  # Kanban and Backlog (=jira.org=), each showing the space's tab when it has one
  # and opening it otherwise, so a companion closed by hand, or never opened, is
  # one click away. Kanban and Backlog wait for =jira-board= to name the folder's
  # Jira project; Notes and the Jira tabs are for spaces on this computer.

  # The tab bar is Herdr's own =sheet-tabs=, which names =new-menu= in its code,
  # so =tabs-plus= is derived from it on every switch: a copy whose =+= opens
  # =new-menu-plus=, in a popup tall enough for it. Should an update change that
  # line, the copy is not made and the layout keeps Herdr's =sheet-tabs=.

  home.file.".config/herdr-app/mods/new-menu-plus" = {
    source = ./herdr-app/new-menu-plus;
    recursive = true;
  };

  home.activation.herdrAppTabsPlus = lib.hm.dag.entryAfter [ "linkGeneration" ] ''
    app="$HOME/.config/herdr-app"
    open='openOverlay({ mod: "new-menu", kind: "popup", width: 250, height: 512 })'
    if [ -f "$app/mods/sheet-tabs/main.js" ] && grep -qF "$open" "$app/mods/sheet-tabs/main.js"; then
      run rm -rf "$app/mods/tabs-plus"
      run mkdir -p "$app/mods/tabs-plus"
      for f in "$app"/mods/sheet-tabs/*; do
        case "$f" in */main.js) ;; *) run install -m 644 "$f" "$app/mods/tabs-plus/" ;; esac
      done
      ${lib.getExe pkgs.gnused} 's/openOverlay({ mod: "new-menu", kind: "popup", width: 250, height: 512 })/openOverlay({ mod: "new-menu-plus", kind: "popup", width: 250, height: 720 })/' \
        "$app/mods/sheet-tabs/main.js" > "$app/mods/tabs-plus/main.js.new" \
        && run mv "$app/mods/tabs-plus/main.js.new" "$app/mods/tabs-plus/main.js"
    else
      run rm -rf "$app/mods/tabs-plus"
    fi
  '';

  # A layout that shows it

  # Layouts name their mods, and the shipped =main= layout is also rewritten on
  # every start, so a layout of its own, =herdr-plus=, is derived from it on
  # every switch. =main= draws the whole sidebar with one mod, =sheet-side=, in
  # a block per part (=top=, =spaces=, =agents=, =foot=). =herdr-plus= is the same
  # tree with =spaces-plus= and =agents-plus= in the blocks of those two parts, the
  # footer dropped, the =requests= panel added under the agents, =tabs-plus= in
  # place of =sheet-tabs= when it could be made, =pane-plus= in place of the
  # =sheet-pane= header, =toolbar= in the strip under the work area, and quieter
  # pane frames: no border on panes without the focus, and on the focused one
  # only an outline in the theme's dim colour, so a tab's only pane has none and a
  # split shows which pane is active. A chat is a second pane over its terminal,
  # and Herdr frames that like a split: it gets the dim outline too. The "Search
  # or run" box =sheet-side= draws above its spaces goes with them; =cmd-shift-p=
  # still opens the same palette. Deriving
  # it each time keeps it in step with Herdr's updates to =main=; edits made to
  # =herdr-plus= from inside the app last until the next switch. Herdr picks the
  # file up live. The keys that drive =agents-plus= reach it only while a layout
  # showing it is up, so the first time the file is made, a running app is
  # switched to it; after that the app remembers the choice, and =cmd-shift-l=
  # cycles layouts. Nothing happens on a machine where the app has never run.

  home.activation.herdrAppLayout = lib.hm.dag.entryAfter [ "herdrAppTabsPlus" ] ''
    app="$HOME/.config/herdr-app"
    if [ -f "$app/layouts/main.json" ]; then
      first=; [ -f "$app/layouts/herdr-plus.json" ] || first=1
      tabsplus=false; [ -f "$app/mods/tabs-plus/main.js" ] && tabsplus=true
      tmp="$(mktemp)"
      if ${lib.getExe pkgs.jq} --argjson tabsplus "$tabsplus" 'walk(if type == "object" and .mod == "sheet-tabs" and $tabsplus then .mod = "tabs-plus" else . end) | walk(if type == "object" and has("children") then .children |= map(select(.id? != "sidebar-footer")) else . end) | walk(if type == "object" and .mod == "sheet-side" and .props.part == "agents" then { mod: "agents-plus" } elif type == "object" and .mod == "sheet-side" and .props.part == "spaces" then { mod: "spaces-plus" } elif type == "object" and .mod == "sheet-pane" then .mod = "pane-plus" elif type == "object" and .id == "work-bottom" then { id: "status", type: "block", size: { px: 28 }, content: { mod: "toolbar" } } elif type == "object" and has("focus") and has("border") then .lone = false | .border = { width: 1, color: "background" } | .focus = { width: 1, color: "dim" } else . end) | walk(if type == "object" and .id == "sidebar-lists" and ([.children[]?.id] | index("requests") | not) then .children += [{ id: "requests", type: "block", size: { weight: 1 }, min: 36, content: { mod: "requests" } }] else . end) | walk(if type == "object" and (.id == "agents" or .id == "requests") and has("min") then .min = 36 else . end)' \
          "$app/layouts/main.json" > "$tmp"; then
        run install -m 644 "$tmp" "$app/layouts/herdr-plus.json"
        if [ -n "$first" ] && [ -S "$app/herdr-app.sock" ] && command -v herdr-app >/dev/null; then
          run herdr-app do layout.switch --name herdr-plus >/dev/null 2>&1 || true
        fi
      else
        warnEcho "could not derive the herdr-plus layout from $app/layouts/main.json"
      fi
      rm -f "$tmp"
    fi
  '';

  # Tokyo Night, storm when dark and day when light

  # The same pairing tuicr and the editors use. Herdr ships no Tokyo Night, so
  # the two palettes are theme files beside this module (=herdr-app/themes=):
  # the terminal colors are tokyonight's, and a few panel colors (chrome, border,
  # accent and the agent states) are set from the same palette rather than left
  # to Herdr's derivation. They are copied in rather than linked, since Herdr
  # reads =themes/= as its own folder, and =settings.json= gets a =theme= that
  # follows the system appearance, merged the same way as the keys below.

  home.activation.herdrAppTheme = lib.hm.dag.entryAfter [ "linkGeneration" ] ''
    app="$HOME/.config/herdr-app"
    if [ -d "$app" ]; then
      run mkdir -p "$app/themes"
      run install -m 644 ${./herdr-app/themes/tokyonight-storm.json} "$app/themes/tokyonight-storm.json"
      run install -m 644 ${./herdr-app/themes/tokyonight-day.json} "$app/themes/tokyonight-day.json"
      if [ -f "$app/settings.json" ]; then
        tmp="$(mktemp)"
        if ${lib.getExe pkgs.jq} '.theme = {"light": "tokyonight-day", "dark": "tokyonight-storm"}' "$app/settings.json" > "$tmp"; then
          if ! cmp -s "$tmp" "$app/settings.json"; then run install -m 644 "$tmp" "$app/settings.json"; fi
        else
          warnEcho "could not set Herdr's theme in $app/settings.json"
        fi
        rm -f "$tmp"
      fi
    fi
  '';

  # Keys for the agents that need you

  # =cmd-]= and =cmd-[= already step through the agents list in the order it
  # shows. Added on top of them, and =cmd-p= moved to =picker-plus=:

  # | Key           | Does                                                  |
  # |---------------+-------------------------------------------------------|
  # | =cmd-j=       | jump to the next agent that needs you                 |
  # | =cmd-p=, =cmd-k= | fuzzy-find an agent by its session title, a tab or a space |
  # | =cmd-shift-j= | cycle the agents list's filter                        |
  # | =cmd-;=       | leader: which-key panel, jump, model and effort, music |
  # | =cmd-n=       | launcher: new session with machine, agent, model, effort |
  # | =cmd-shift-c= | the focused Claude as a chat, and back to its terminal |
  # | =cmd-shift-r= | the focused agent's review (its MRs tab), and back        |
  # | =cmd-shift-f= | search the agents list (within the current filter)    |

  # =keys.json= is the app's and stays writable: any edit marks it as the
  # person's, after which Herdr stops adding its new default keys to it, so
  # these are merged into the existing file on every switch rather than written
  # over it, and the declared keys win. Before the app's first start there is no
  # file to merge into, and nothing is written.

  home.activation.herdrAppKeys =
    let
      keys = pkgs.writeText "herdr-app-keys.json" (
        builtins.toJSON {
          global = {
            "cmd-j" = "agents-plus.attention";
            "cmd-p" = "mod.open:picker-plus";
            "cmd-k" = "mod.open:picker-plus";
            "cmd-shift-j" = "agents-plus.filter";
            "cmd-shift-r" = "agents-plus.review";
            "cmd-;" = "mod.open:leader";
            "cmd-n" = "mod.open:launcher";
            "cmd-shift-c" = "agents-plus.chat";
            "cmd-shift-f" = "agents-plus.search";
          };
        }
      );
    in
    lib.hm.dag.entryAfter [ "linkGeneration" ] ''
      file="$HOME/.config/herdr-app/keys.json"
      if [ -f "$file" ]; then
        tmp="$(mktemp)"
        if ${lib.getExe pkgs.jq} -s '.[0] * .[1]' "$file" ${keys} > "$tmp"; then
          if ! cmp -s "$tmp" "$file"; then run install -m 644 "$tmp" "$file"; fi
        else
          warnEcho "could not merge Herdr's keys into $file"
        fi
        rm -f "$tmp"
      fi
    '';
}

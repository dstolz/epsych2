function OpenQuickAddSubjects(self)
% OpenQuickAddSubjects(self)
% Open the quick Add Subjects dialog: the project Subjects & Projects was last
% left on, its active members, tick and add.
%
% The fast path for the everyday case of putting the next animal into the
% session, without opening the whole roster manager. Like the manager's Add
% Checked to Session it REPLACES the session's subject list by default; its
% "Keep subjects already in the session" checkbox adds to it instead. The
% window is built once and kept hidden between uses, so every open after the
% first is a repaint.
%
% The toolbar tool and menu item carry the 'setup' tag prefix, so
% UpdateGUIstate disables them while a session runs -- unlike the manager,
% this dialog has nothing to offer mid-run.
%
% See also: gui.QuickAddSubjects, epsych.RunExpt.OpenSubjectManager,
%   documentation/gui/gui_QuickAddSubjects.md
arguments
    self
end

try
    gui.QuickAddSubjects.open(self);
catch ME
    vprintf(0, 1, ME);
    uialert(self.H.figure1, ...
        sprintf('The Add Subjects window could not be opened:\n\n%s', ME.message), ...
        'EPsych', 'Icon', 'error');
end

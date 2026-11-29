import React from 'react';
import {AbsoluteFill, Easing, interpolate, spring, useCurrentFrame, useVideoConfig} from 'remotion';
import {Background} from '../components/Background';
import {Finger} from '../components/Finger';
import {Phone, PhonePose} from '../components/Phone';
import {Screens} from '../components/Screens';
import {loadRubik} from '../fonts';
import {theme} from '../theme';
import points from '../../public/mgr_tasks/points.json';

// Story: the "משימות" tab of מסך מנהלים (V5.7.0, managers only).
// No text, no sound.
// 1. The tab: the cards with their columns.
// 2. Scroll to "עדכון סטטוס", tap "בלי עדכון מעל שבוע": a chip, the other
//    cards follow.
// 3. Down to the table: only the tasks of that column.
// 4. Back up, "תמונת מצב לצוות": the team picture.
// Screens: shavtzak/tool/story_capture/mgr_tasks_capture_test.dart (the real
// MgrTasksView with made-up tasks), coordinates from its points.json.
export const MGR_TASKS_FRAMES = 450;

const clamp = {extrapolateLeft: 'clamp' as const, extrapolateRight: 'clamp' as const};
type Box = {x: number; y: number; left: number; top: number; width: number; height: number};
const P = points as Record<string, Box>;

// A pose that puts screen point (fx, fy) at the canvas centre.
const focus = (fx: number, fy: number, scale: number): PhonePose => ({
  x: 540 - (fx - 195) * scale,
  y: 960 - (fy - 422) * scale,
  scale,
});

// Frames.
const SCROLL = 70; // 01 -> 02
const TAP_COL = 120; // tap the column, 02 -> 03
const TABLE = 190; // 03 -> 04
const BACK = 265; // 04 -> 01 (filter cleared)
const TAP_OVERVIEW = 300; // tap the button, 01 -> 05

const WIDE = {fx: 195, fy: 430, scale: 2.15};
const PICTURE = {fx: 195, fy: 210, scale: 2.7};

export const MgrTasks: React.FC = () => {
  loadRubik();
  const frame = useCurrentFrame();
  const {fps} = useVideoConfig();

  const rise = spring({frame, fps, config: {damping: 16}});
  // Push in on the team picture once it opens.
  const z = interpolate(frame, [TAP_OVERVIEW + 12, TAP_OVERVIEW + 48], [0, 1], {
    ...clamp,
    easing: Easing.inOut(Easing.cubic),
  });
  const p = focus(
    WIDE.fx + (PICTURE.fx - WIDE.fx) * z,
    WIDE.fy + (PICTURE.fy - WIDE.fy) * z,
    WIDE.scale + (PICTURE.scale - WIDE.scale) * z,
  );
  const pose: PhonePose = {...p, y: p.y + (1 - rise) * 500, opacity: rise};

  // The chip glows as the filter lands.
  const chipGlow = interpolate(frame, [TAP_COL + 4, TAP_COL + 14, TAP_COL + 50, TAP_COL + 62], [0, 1, 1, 0], clamp);
  const chip = P.chip;

  return (
    <AbsoluteFill style={{overflow: 'hidden'}}>
      <Background />
      <Phone pose={pose}>
        <Screens
          fade={10}
          steps={[
            {src: 'mgr_tasks/01_tab.png', at: 0},
            {src: 'mgr_tasks/02_status_card.png', at: SCROLL},
            {src: 'mgr_tasks/03_filtered.png', at: TAP_COL},
            {src: 'mgr_tasks/04_table.png', at: TABLE},
            {src: 'mgr_tasks/01_tab.png', at: BACK},
            {src: 'mgr_tasks/05_overview.png', at: TAP_OVERVIEW},
          ]}
        />
        {chipGlow > 0 && (
          <div
            style={{
              position: 'absolute',
              left: chip.left - 4,
              top: chip.top - 4,
              width: chip.width + 8,
              height: chip.height + 8,
              borderRadius: 24,
              border: `2px solid ${theme.primary}`,
              boxShadow: `0 0 14px ${theme.primary}`,
              opacity: chipGlow,
            }}
          />
        )}
        <Finger
          show={[SCROLL + 8, TAP_COL + 20]}
          path={[
            {f: SCROLL + 8, x: 250, y: 560},
            {f: TAP_COL - 6, x: P.quietColumn.x, y: P.quietColumn.y + 20},
            {f: TAP_COL + 20, x: P.quietColumn.x, y: P.quietColumn.y + 20},
          ]}
          taps={[TAP_COL]}
        />
        <Finger
          show={[BACK + 4, TAP_OVERVIEW + 18]}
          path={[
            {f: BACK + 4, x: 250, y: 420},
            {f: TAP_OVERVIEW - 6, x: P.overviewButton.x, y: P.overviewButton.y + 8},
            {f: TAP_OVERVIEW + 18, x: P.overviewButton.x, y: P.overviewButton.y + 8},
          ]}
          taps={[TAP_OVERVIEW]}
        />
      </Phone>
    </AbsoluteFill>
  );
};

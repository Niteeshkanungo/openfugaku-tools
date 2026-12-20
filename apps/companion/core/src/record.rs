//! Crux state machine and property formatting for the Record (live view) tab.
pub(crate) mod worker;

use crux_core::capability::Operation;
use facet::Facet;
use fujimod_ptp::{Property, Value};
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;

pub const DEFAULT_FOCUS_COLUMNS: u8 = 13;
pub const DEFAULT_FOCUS_ROWS: u8 = 7;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize, Facet)]
#[repr(C)]
pub enum RecordTransport {
    #[default]
    PersonalHotspot,
    CameraRemoteAp,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize, Facet)]
#[repr(C)]
pub enum RecordPhase {
    #[default]
    Idle,
    Connecting,
    Live,
    Capturing,
    Recording,
    Stopping,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, Facet)]
pub struct FocusPoint {
    pub column: u8,
    pub row: u8,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize, Facet)]
pub struct RecordControl {
    pub code: u16,
    pub label: String,
    pub value: String,
    pub writable: bool,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize, Facet)]
#[repr(C)]
pub enum RecordCommand {
    Shutter,
    ToggleMovie,
    StepShutter(bool),
    StepAperture(bool),
    StepCompensation(bool),
    Focus { column: u8, row: u8 },
    UnlockFocus,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize, Facet)]
#[repr(C)]
pub enum RecordInput {
    SelectTransport(RecordTransport),
    Start,
    Stop,
    Command(RecordCommand),
    StateChanged {
        phase: RecordPhase,
        camera: Option<String>,
        status: String,
        controls: Vec<RecordControl>,
        frame_count: u64,
        is_recording: bool,
    },
    Failed(String),
    Ended,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize, Facet)]
#[repr(C)]
pub enum RecordEffect {
    Start {
        transport: RecordTransport,
        wifi: Option<u32>,
        destination: String,
        camera: Option<String>,
        address: Option<String>,
    },
    Stop,
    Command(RecordCommand),
}

impl Operation for RecordEffect {
    type Output = ();
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Facet)]
pub struct RecordScreen {
    pub transport: RecordTransport,
    pub phase: RecordPhase,
    pub camera: Option<String>,
    pub status: String,
    pub error: Option<String>,
    pub can_start: bool,
    pub can_stop: bool,
    pub can_shoot: bool,
    pub can_select_transport: bool,
    pub is_recording: bool,
    pub recording_seconds: u32,
    pub frame_count: u64,
    pub focus_columns: u8,
    pub focus_rows: u8,
    pub focus_point: Option<FocusPoint>,
    pub controls: Vec<RecordControl>,
}

#[derive(Default)]
pub struct Recorder {
    transport: RecordTransport,
    phase: RecordPhase,
    camera: Option<String>,
    status: String,
    error: Option<String>,
    controls: Vec<RecordControl>,
    frame_count: u64,
    is_recording: bool,
    recording_ticks: u32,
    focus_point: Option<FocusPoint>,
    studio: bool,
}

impl Recorder {
    #[cfg(any(test, feature = "studio"))]
    pub fn studio() -> Self {
        Self {
            transport: RecordTransport::PersonalHotspot,
            phase: RecordPhase::Live,
            camera: Some("X70".into()),
            status: "Live".into(),
            error: None,
            controls: vec![
                RecordControl {
                    code: 0x500d,
                    label: "Shutter".into(),
                    value: "1/250".into(),
                    writable: true,
                },
                RecordControl {
                    code: 0x5007,
                    label: "Aperture".into(),
                    value: "f/2.8".into(),
                    writable: true,
                },
                RecordControl {
                    code: 0x5010,
                    label: "EV".into(),
                    value: "0.0".into(),
                    writable: true,
                },
                RecordControl {
                    code: 0x500f,
                    label: "ISO".into(),
                    value: "400".into(),
                    writable: false,
                },
                RecordControl {
                    code: 0x5005,
                    label: "WB".into(),
                    value: "Auto".into(),
                    writable: false,
                },
            ],
            frame_count: 120,
            is_recording: false,
            recording_ticks: 0,
            focus_point: Some(FocusPoint { column: 7, row: 4 }),
            studio: true,
        }
    }

    pub fn is_active(&self) -> bool {
        !matches!(self.phase, RecordPhase::Idle)
    }

    pub fn is_recording(&self) -> bool {
        self.is_recording
    }

    pub fn pulse(&mut self) -> bool {
        if self.is_recording {
            self.recording_ticks = self.recording_ticks.saturating_add(1);
            true
        } else {
            false
        }
    }

    pub fn update(
        &mut self,
        input: RecordInput,
        wifi: Option<u32>,
        destination: String,
        camera: Option<String>,
        address: Option<String>,
    ) -> (Option<RecordEffect>, bool) {
        match input {
            RecordInput::SelectTransport(transport) => {
                if !self.is_active() {
                    self.transport = transport;
                    self.error = None;
                }
                (None, false)
            }
            RecordInput::Start => {
                if self.is_active() {
                    return (None, false);
                }
                self.error = None;
                self.frame_count = 0;
                self.is_recording = false;
                self.recording_ticks = 0;
                self.focus_point = None;
                if self.studio {
                    self.phase = RecordPhase::Live;
                    self.camera = camera.or_else(|| Some("X70".into()));
                    self.status = "Live".into();
                    return (None, false);
                }
                self.phase = RecordPhase::Connecting;
                self.status = match self.transport {
                    RecordTransport::PersonalHotspot => "Waiting for camera on Personal Hotspot…".into(),
                    RecordTransport::CameraRemoteAp => "Connecting to Camera Remote…".into(),
                };
                let stop_sync = self.transport == RecordTransport::PersonalHotspot;
                (
                    Some(RecordEffect::Start {
                        transport: self.transport,
                        wifi,
                        destination,
                        camera,
                        address,
                    }),
                    stop_sync,
                )
            }
            RecordInput::Stop => {
                if !self.is_active() {
                    return (None, false);
                }
                if self.studio {
                    self.phase = RecordPhase::Idle;
                    self.is_recording = false;
                    self.recording_ticks = 0;
                    self.status.clear();
                    return (None, false);
                }
                self.phase = RecordPhase::Stopping;
                self.status = "Stopping live view…".into();
                (Some(RecordEffect::Stop), false)
            }
            RecordInput::Command(command) => {
                if !matches!(self.phase, RecordPhase::Live | RecordPhase::Recording) {
                    return (None, false);
                }
                let command = match command {
                    RecordCommand::Focus { column, row } => {
                        let column = column.clamp(1, DEFAULT_FOCUS_COLUMNS);
                        let row = row.clamp(1, DEFAULT_FOCUS_ROWS);
                        self.focus_point = Some(FocusPoint { column, row });
                        RecordCommand::Focus { column, row }
                    }
                    RecordCommand::UnlockFocus => {
                        self.focus_point = None;
                        RecordCommand::UnlockFocus
                    }
                    other => other,
                };
                if self.studio {
                    match command {
                        RecordCommand::ToggleMovie => {
                            self.is_recording = !self.is_recording;
                            self.recording_ticks = 0;
                            self.phase = if self.is_recording {
                                RecordPhase::Recording
                            } else {
                                RecordPhase::Live
                            };
                            self.status = if self.is_recording {
                                "Recording".into()
                            } else {
                                "Live".into()
                            };
                        }
                        RecordCommand::Shutter => {
                            self.status = "Photo captured".into();
                        }
                        _ => {}
                    }
                    return (None, false);
                }
                match command {
                    RecordCommand::Shutter if !self.is_recording => {
                        self.phase = RecordPhase::Capturing;
                        self.status = "Capturing…".into();
                    }
                    _ => {}
                }
                (Some(RecordEffect::Command(command)), false)
            }
            RecordInput::StateChanged {
                phase,
                camera,
                status,
                controls,
                frame_count,
                is_recording,
            } => {
                if !is_recording || !self.is_recording {
                    self.recording_ticks = 0;
                }
                self.phase = phase;
                if camera.is_some() {
                    self.camera = camera;
                }
                self.status = status;
                if !controls.is_empty() {
                    self.controls = controls;
                }
                self.frame_count = frame_count;
                self.is_recording = is_recording;
                self.error = None;
                (None, false)
            }
            RecordInput::Failed(message) => {
                self.error = Some(message);
                if matches!(self.phase, RecordPhase::Capturing) {
                    self.phase = if self.is_recording {
                        RecordPhase::Recording
                    } else {
                        RecordPhase::Live
                    };
                }
                (None, false)
            }
            RecordInput::Ended => {
                self.phase = RecordPhase::Idle;
                self.is_recording = false;
                self.recording_ticks = 0;
                self.status.clear();
                (None, false)
            }
        }
    }

    pub fn view(&self) -> RecordScreen {
        let active = self.is_active();
        RecordScreen {
            transport: self.transport,
            phase: self.phase,
            camera: self.camera.clone(),
            status: self.status.clone(),
            error: self.error.clone(),
            can_start: !active,
            can_stop: active && self.phase != RecordPhase::Stopping,
            can_shoot: matches!(self.phase, RecordPhase::Live | RecordPhase::Recording),
            can_select_transport: !active,
            is_recording: self.is_recording,
            recording_seconds: self.recording_ticks / 2,
            frame_count: self.frame_count,
            focus_columns: DEFAULT_FOCUS_COLUMNS,
            focus_rows: DEFAULT_FOCUS_ROWS,
            focus_point: self.focus_point,
            controls: self.controls.clone(),
        }
    }
}

/// Curated exposure controls rendered in the Record tab strip.
pub(crate) struct ControlTracker {
    values: BTreeMap<u16, (String, bool)>,
}

impl ControlTracker {
    pub(crate) fn new() -> Self {
        Self {
            values: BTreeMap::new(),
        }
    }

    pub(crate) fn apply_properties(&mut self, properties: &[Property]) {
        for prop in properties {
            if control_label(prop.code).is_some() {
                let value = format_property_value(prop.code, &prop.current);
                self.values.insert(prop.code, (value, prop.writable));
            }
        }
    }

    pub(crate) fn apply_changes(&mut self, changes: &[(u16, u32)]) {
        for &(code, raw) in changes {
            if control_label(code).is_some() {
                let writable = self.values.get(&code).is_none_or(|(_, w)| *w);
                let value = format_raw_value(code, raw);
                self.values.insert(code, (value, writable));
            }
        }
    }

    pub(crate) fn snapshot(&self) -> Vec<RecordControl> {
        const ORDER: &[(u16, u16)] = &[
            (0x500d, 0xd219), // Shutter speed
            (0x5007, 0xd218), // Aperture
            (0x5010, 0x5010), // Exposure compensation
            (0x500f, 0xd02a), // ISO
            (0x5005, 0x5005), // White balance
        ];
        let mut controls = Vec::new();
        for &(primary, alt) in ORDER {
            let entry = self
                .values
                .get(&primary)
                .map(|v| (primary, v))
                .or_else(|| self.values.get(&alt).map(|v| (alt, v)));
            if let Some((code, (value, writable))) = entry
                && let Some(label) = control_label(code)
            {
                controls.push(RecordControl {
                    code,
                    label: label.into(),
                    value: value.clone(),
                    writable: *writable,
                });
            }
        }
        controls
    }
}

fn control_label(code: u16) -> Option<&'static str> {
    match code {
        0x500d | 0xd219 => Some("Shutter"),
        0x5007 | 0xd218 => Some("Aperture"),
        0x5010 => Some("EV"),
        0x500f | 0xd02a => Some("ISO"),
        0x5005 => Some("WB"),
        _ => None,
    }
}

fn format_property_value(code: u16, value: &Value) -> String {
    let raw = match *value {
        Value::U8(v) => u32::from(v),
        Value::I8(v) => v as i32 as u32,
        Value::U16(v) => u32::from(v),
        Value::I16(v) => v as i32 as u32,
        Value::U32(v) => v,
        Value::I32(v) => v as u32,
        _ => return "—".into(),
    };
    format_raw_value(code, raw)
}

fn format_raw_value(code: u16, raw: u32) -> String {
    match code {
        0x5007 | 0xd218 => {
            if raw == 0 {
                "Auto".into()
            } else {
                let f = f64::from(raw) / 100.0;
                format!("f/{f:.1}").trim_end_matches(".0").to_owned()
            }
        }
        0x5010 => {
            let signed = raw as i16;
            if signed == 0 {
                "0.0".into()
            } else {
                let ev = f64::from(signed) / 1000.0;
                format!("{ev:+.1}")
            }
        }
        0x500f | 0xd02a => {
            let iso = raw & 0x00ff_ffff;
            if raw == 0xffff || iso == 0 {
                "Auto".into()
            } else {
                iso.to_string()
            }
        }
        0x500d | 0xd219 => {
            if raw == 0 || raw == 0xffff_ffff {
                "Auto".into()
            } else if raw >= 10_000 {
                let secs = f64::from(raw) / 10_000.0;
                format!("{secs:.1}s").replace(".0s", "s")
            } else {
                let denom = (10_000.0 / f64::from(raw)).round() as u32;
                format!("1/{denom}")
            }
        }
        0x5005 => match raw as u16 {
            0x0002 => "Auto".into(),
            0x0004 => "Daylight".into(),
            0x0006 => "Incandescent".into(),
            0x8001 => "Fluorescent 1".into(),
            0x8002 => "Fluorescent 2".into(),
            0x8003 => "Fluorescent 3".into(),
            0x8006 => "Shade".into(),
            0x800a => "Custom".into(),
            0x800d => "Kelvin".into(),
            other => format!("0x{other:04x}"),
        },
        _ => raw.to_string(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn transport_selection_and_hotspot_stops_sync() {
        let mut r = Recorder::default();
        assert_eq!(r.view().transport, RecordTransport::PersonalHotspot);
        let (eff, stop_sync) = r.update(
            RecordInput::Start,
            None,
            "iPhone".into(),
            Some("X70".into()),
            None,
        );
        assert!(stop_sync);
        assert!(matches!(
            eff,
            Some(RecordEffect::Start {
                transport: RecordTransport::PersonalHotspot,
                ..
            })
        ));
        // Cannot change transport while active.
        r.update(
            RecordInput::SelectTransport(RecordTransport::CameraRemoteAp),
            None,
            "iPhone".into(),
            None,
            None,
        );
        assert_eq!(r.view().transport, RecordTransport::PersonalHotspot);

        r.update(RecordInput::Ended, None, "iPhone".into(), None, None);
        r.update(
            RecordInput::SelectTransport(RecordTransport::CameraRemoteAp),
            None,
            "iPhone".into(),
            None,
            None,
        );
        assert_eq!(r.view().transport, RecordTransport::CameraRemoteAp);
        let (eff, stop_sync) = r.update(
            RecordInput::Start,
            Some(0xc0a8_0002),
            "iPhone".into(),
            None,
            None,
        );
        assert!(!stop_sync);
        assert!(matches!(
            eff,
            Some(RecordEffect::Start {
                transport: RecordTransport::CameraRemoteAp,
                wifi: Some(0xc0a8_0002),
                ..
            })
        ));
    }

    #[test]
    fn focus_point_clamps_to_camera_grid() {
        let mut r = Recorder::studio();
        r.update(
            RecordInput::Command(RecordCommand::Focus {
                column: 0,
                row: 99,
            }),
            None,
            String::new(),
            None,
            None,
        );
        assert_eq!(
            r.view().focus_point,
            Some(FocusPoint {
                column: 1,
                row: DEFAULT_FOCUS_ROWS,
            })
        );
        r.update(
            RecordInput::Command(RecordCommand::UnlockFocus),
            None,
            String::new(),
            None,
            None,
        );
        assert_eq!(r.view().focus_point, None);
    }

    #[test]
    fn control_tracker_formats_exposure_values() {
        let mut tracker = ControlTracker::new();
        tracker.apply_changes(&[
            (0x500d, 40),
            (0x5007, 280),
            (0x5010, (-333i16) as u16 as u32),
            (0x500f, 800),
            (0x5005, 0x0004),
        ]);
        let controls = tracker.snapshot();
        let pairs: Vec<_> = controls
            .iter()
            .map(|c| (c.label.as_str(), c.value.as_str()))
            .collect();
        assert_eq!(
            pairs,
            [
                ("Shutter", "1/250"),
                ("Aperture", "f/2.8"),
                ("EV", "-0.3"),
                ("ISO", "800"),
                ("WB", "Daylight"),
            ]
        );
    }
}

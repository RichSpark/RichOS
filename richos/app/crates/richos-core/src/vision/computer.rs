//! Only the job session sees observations. The Mac owns approval and each effect.
use serde_json::{json, Value};
pub const SERVER: &str = "richos_vision";

const BEGIN: &str = "Do a job on the Mac across apps and pages. Name all required apps as installed or Default browser. You can save requested window screenshots as PNGs in Pictures/RichVision and this chat’s Output. The Mac already has the original request. Add only essential context from this conversation. The person’s okay on the Mac starts it, given for this job or before for a time or always. A separate receipt arrives here. Never start another copy or use other tools to work around a stop.";

const SENDINGS: &str = "Every message the person clearly asked to have sent, one entry for each message. to, cc and bcc say who stands in which field, each as name <address> when you know both: cc whoever gets a copy, bcc whoever gets a blind copy that the others must not see, to everyone else. Leave cc and bcc out when nobody was meant for them. what says in a few words what goes to them. words is what the person wrote or said that asks for it. The list is empty when they did not clearly ask for a sending: a draft, something they want to see first, an unclear wish, a word not to send and an order they took back. A message on this list may go without another question. Any other has one.";

pub(crate) fn conversation() -> Value {
    let mut list = tools();
    list["tools"]
        .as_array_mut()
        .unwrap()
        .retain(|t| matches!(t["name"].as_str(), Some("begin" | "resume" | "answer" | "sendings" | "stop")));
    let begin = &mut list["tools"][0]["inputSchema"];
    begin["properties"]["context"] = json!({"type":"string","maxLength":1000});
    begin["required"] = json!(["apps", "send"]);
    list
}

pub(crate) fn steps() -> Value {
    let mut list = tools();
    list["tools"].as_array_mut().unwrap().retain(|t| {
        !matches!(
            t["name"].as_str(),
            Some("begin" | "finish" | "resume" | "answer" | "sendings" | "stop")
        )
    });
    list
}

pub fn tools() -> Value {
    let point =
        json!({"type":"array","minItems":2,"maxItems":2,"items":{"type":"integer","minimum":0}});
    let string = json!({"type":"string","minLength":1,"maxLength":2000});
    let names = json!({"type":"array","maxItems":6,"items":{"type":"string","maxLength":128}});
    let whom = json!({"type":"array","maxItems":20,"uniqueItems":true,"items":{"type":"string","minLength":1,"maxLength":180}});
    let sendings = json!({"type":"array","maxItems":20,"description":SENDINGS,"items":{"type":"object","required":["to","what","words"],"additionalProperties":false,"properties":{
        "to":whom,"cc":whom,"bcc":whom,
        "what":{"type":"string","minLength":1,"maxLength":300},"words":{"type":"string","minLength":1,"maxLength":600}}}});
    let mut list = vec![];
    let mut add = |name: &str, description: &str, mut fields: Value, needs_frame: bool| {
        if needs_frame {
            fields["frame"] = json!({"type":"integer","minimum":1});
        }
        let required: Vec<_> = fields.as_object().unwrap().keys().collect();
        list.push(json!({"name":name,"description":description,
            "inputSchema":{"type":"object","properties":fields,"required":required,"additionalProperties":false}}));
    };
    add("begin", BEGIN, json!({"apps":names,"new_window_in":names,"private_window_in":names,"send":sendings,
        "task":{"type":"string","maxLength":600,"description":"The whole job for the approval card, whenever the latest message alone does not say it."}}), false);
    add("resume","Only for the person's explicit continuation or answer to a pending RichVision question. Their actual reply goes to the same paused job. Never for an unrelated turn or after Stop.",json!({}),false);
    add("answer","Supply a missing fact for a pending computer question from the current conversation only. Never supply a permission, credential, guess, new instruction or answer to a sign-in or takeover.",json!({"text":string}),false);
    add("sendings","Hand over again what the person asked to be sent, after they wrote something new while a job runs or is paused. Their new message ended the list you gave before. Call it before resume.",json!({"send":sendings}),false);
    add("stop","End the running computer job of this conversation at once because the person wants it to end. Needs no approval. Answers with the steps that ran.",json!({}),false);
    add("ask","Pause for a genuinely missing decision or for the person to sign in privately. Give one short question. Never ask for a password. Wait for their answer and a fresh observation here.",json!({"text":string}),true);
    add("new_window","Open a new window or document of this app for the job. Only it comes forward.",json!({}),true);
    add("new_private_window","Open a new private or Incognito window of this browser for the job, when the person asks for one. From then on addresses open only in the job's private windows.",json!({}),true);
    add("window","Bring forward one of this approved app's windows. Use its number from other_windows or already_open in the latest frame.",json!({"number":{"type":"integer","minimum":1,"maximum":64}}),true);
    add("screenshot","Only while the app is visibly loading or no picture is available, wait briefly and look again. Do not request a second picture after an ordinary action. Every action already returns a fresh view. Use only its frame number for the next action. Coordinates are pixels from top left. Check the destination before reporting success.",json!({}),false);
    add(
        "save_picture",
        "Only when the person asked for screenshots. Save this exact approved window frame as a local PNG in Pictures/RichVision and the original chat's Output. Use only letters, digits, spaces, hyphens or underscores for the title. Never use developer tools or system screenshot shortcuts. Before saving, enlarge the window, frame the whole subject as closely as possible and hide overlapping pins, labels or panels while keeping any scale, measurement and attribution visible. Never save secrets or unrelated content. For Street View give live links with viewpoint, heading, pitch and field of view instead of screenshots or measurements and explain why. Keep using this frame. Report the count and returned paths.",
        json!({"title":{"type":"string","minLength":1,"maxLength":80}}),
        true,
    );
    add("open","Activate an app by name or open an HTTPS page for this job in an approved browser. If the job genuinely needs one more app, opening it by name asks the person first where they have not allowed it already. Never execute code or open a download.",json!({"text":string}),true);
    add(
        "left_click",
        "Click an ordinary visible target once. If someone else receives something, money moves or something would be permanently lost, use confirm_click instead.",
        json!({"coordinate":point}),
        true,
    );
    add(
        "confirm_click",
        "For a requested consequential action. For email choose mail and give the actual recipient, subject and message. List all remaining effects for this job in order, one object per action. target must be the exact destination as shown in a visible control (for email the address by itself or the exact displayed contact name if the address is hidden). details describes the action, item, amount or actual message. Verify that the visible button and destination match the first effect. One approval covers this list. For a message the target names everyone in To, Cc and Bcc. The Mac knows what the person already asked to be sent and decides whether it still asks them. Each call clicks only the first target. For the next target pass the same list without its first entry. Never retry a possible effect.",
        json!({"coordinate":point,"kind":{"type":"string","enum":["mail","send","buy","pay","delete","other"]},"effects":{"type":"array","minItems":1,"maxItems":20,"uniqueItems":true,"items":{"type":"object","required":["target","details"],"additionalProperties":false,"properties":{"target":{"type":"string","minLength":1,"maxLength":180},"details":{"type":"string","minLength":1,"maxLength":1000}}}}}),
        true,
    );
    add(
        "right_click",
        "Open a context menu at a visible point, for example to measure distance on a map. Choose an item only after checking the new view. Never use a menu to bypass confirmation.",
        json!({"coordinate":point}),
        true,
    );
    add(
        "mouse_move",
        "Hover without clicking.",
        json!({"coordinate":point}),
        true,
    );
    add(
        "left_click_drag",
        "Drag between two visible points inside this window.",
        json!({"start_coordinate":point,"coordinate":point}),
        true,
    );
    add(
        "type",
        "Type in the focused editor. Browser line breaks use Shift-Return in multiline fields. In a web spreadsheet, type one cell at a time and use key Return or Tab to move. Tabs press Tab. No secrets or external effects.",
        json!({"text":string}),
        true,
    );
    add("key","One ordinary key or shortcut, e.g. tab, return, page_down, cmd+n, cmd+a. Never use Return or another shortcut to send or confirm an effect. Use confirm_click on the actual button instead.",json!({"text":string}),true);
    add(
        "scroll",
        "Scroll vertically by lines.",
        json!({"coordinate":point,"scroll_amount":{"type":"integer","minimum":1,"maximum":25},"scroll_direction":{"type":"string","enum":["up","down"]}}),
        true,
    );
    add("finish","Release control immediately once verified or blocked. Report completed changes and any uncertainty. Never retry an uncertain change.",json!({}),false);
    json!({"tools":list})
}

pub fn request(name: &str, mut args: Value) -> Result<Value, String> {
    // Private to the session supervisor. Never offered on either MCP surface.
    if name == "job_state" && args == json!({}) {
        return Ok(json!({"action":"job_state"}));
    }
    if name == "finish" && args.get("stats").is_some() {
        let stats = &args["stats"];
        if stats.is_null() || serde_json::from_value::<[Option<u64>; 5]>(stats.clone()).is_ok() {
            return Ok(json!({"action":"finish","stats":stats}));
        }
        return Err("Invalid session totals.".into());
    }
    if let (true, Some(begin)) = (name == "begin", args.as_object_mut()) {
        begin.entry("task").or_insert_with(|| json!(""));
        begin.entry("new_window_in").or_insert_with(|| json!([]));
        begin.entry("send").or_insert_with(|| json!([]));
        begin.entry("private_window_in").or_insert_with(|| json!([]));
    }
    let definitions = tools();
    let def = definitions["tools"]
        .as_array()
        .unwrap()
        .iter()
        .find(|t| t["name"] == name)
        .ok_or("Unknown action.")?;
    let fields = def["inputSchema"]["properties"].as_object().unwrap();
    let valid = args
        .as_object()
        .is_some_and(|a| a.len() == fields.len() && fields.keys().all(|k| a.contains_key(k)));
    if !valid {
        return Err("Use the exact arguments and latest frame for this action.".into());
    }
    for (k, d) in fields {
        let v = &args[k];
        let ok = match k.as_str() {
            "apps" | "new_window_in" | "private_window_in" => v.as_array().is_some_and(|list| {
                list.len() <= 6
                    && (k != "apps" || !list.is_empty())
                    && list.iter().all(|s| {
                        s.as_str().is_some_and(|s| {
                            !s.trim().is_empty()
                                && s.len() <= 128
                                && !s.contains(['/', ':', '\\'])
                                && !s.chars().any(char::is_control)
                        })
                    })
            }),
            "effects" => v.as_array().is_some_and(|items| {
                (1..=20).contains(&items.len())
                    && items.iter().enumerate().all(|(i, v)| {
                        !items[..i].contains(v)
                            && v.as_object().is_some_and(|o| o.len() == 2)
                            && [("target", 180), ("details", 1000)].iter().all(|(k, n)| {
                                v[*k].as_str().is_some_and(|s| {
                                    !s.trim().is_empty()
                                        && s.trim() == s
                                        && s.chars().count() <= *n
                                        && !s.chars().any(char::is_control)
                                })
                            })
                    })
            }),
            "send" => v.as_array().is_some_and(|list| {
                let text = |v: &Value, most: usize| {
                    v.as_str().is_some_and(|s| !s.trim().is_empty() && s.chars().count() <= most && !s.contains('\0'))
                };
                list.len() <= 20
                    && list.iter().all(|one| {
                        let whom = |v: &Value| {
                            v.as_array().is_some_and(|all| all.len() <= 20 && all.iter().all(|who| text(who, 180)))
                        };
                        one.as_object().is_some_and(|o| {
                            o.keys().all(|k| matches!(k.as_str(), "to" | "cc" | "bcc" | "what" | "words"))
                        }) && whom(&one["to"])
                            && ["cc", "bcc"].iter().all(|k| one.get(k).is_none_or(whom))
                            && ["to", "cc", "bcc"].iter().any(|k| one[k].as_array().is_some_and(|all| !all.is_empty()))
                            && text(&one["what"], 300)
                            && text(&one["words"], 600)
                    })
            }),
            "task" => v
                .as_str()
                .is_some_and(|s| s.chars().count() <= 600 && !s.contains('\0')),
            "text" => v
                .as_str()
                .is_some_and(|s| !s.is_empty() && s.chars().count() <= 2000 && !s.contains('\0')),
            "coordinate" | "start_coordinate" => v.as_array().is_some_and(|a| {
                a.len() == 2 && a.iter().all(|n| n.as_u64().is_some_and(|n| n < 4096))
            }),
            "title" => v.as_str().is_some_and(|s| {
                s.chars().count() <= 80
                    && s.trim() == s
                    && s.chars().any(char::is_alphanumeric)
                    && s.chars()
                        .all(|c| c.is_alphanumeric() || matches!(c, ' ' | '-' | '_'))
            }),
            "number" => v.as_u64().is_some_and(|n| (1..=64).contains(&n)),
            "frame" => v.as_u64().is_some_and(|n| n > 0),
            "kind" | "scroll_direction" => d["enum"].as_array().unwrap().contains(v),
            "scroll_amount" => v.as_u64().is_some_and(|n| (1..=25).contains(&n)),
            _ => false,
        };
        if !ok {
            return Err(format!("Invalid {k}. No input sent."));
        }
    }
    args["action"] = json!(name);
    Ok(args)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn the_conversation_cannot_request_pixels_and_a_job_cannot_grant_itself_access() {
        let chat = conversation();
        assert_eq!(chat["tools"].as_array().unwrap().len(), 5);
        assert_eq!(chat["tools"][3]["name"], "sendings");
        assert_eq!(chat["tools"][4]["name"], "stop");
        assert!(request("stop", json!({})).is_ok());
        assert_eq!(chat["tools"][2]["name"], "answer");
        assert!(request("answer", json!({"text":"Casey","approval":true})).is_err());
        assert_eq!(chat["tools"][1]["name"], "resume");
        assert!(request("resume", json!({"text":"I approve"})).is_err());
        assert!(request("ask", json!({"frame":1,"text":"Which account?"})).is_ok());
        assert_eq!(chat["tools"][0]["name"], "begin");
        let job = steps();
        let names: Vec<_> = job["tools"]
            .as_array()
            .unwrap()
            .iter()
            .filter_map(|v| v["name"].as_str())
            .collect();
        assert!(
            names.contains(&"screenshot") && names.contains(&"ask") && !names.contains(&"resume")
        );
        assert!(!names.contains(&"wait") && !names.contains(&"answer"));
        assert!(!names.contains(&"job_state"));
        assert!(!names.contains(&"begin") && !names.contains(&"finish") && !names.contains(&"stop"));
        // The worker sees pages that can say anything. It has no way to the list.
        assert!(!names.contains(&"sendings") && !job.to_string().contains("\"send\":{"));
    }

    #[test]
    fn inputs_always_name_the_observation_and_never_grant_permission() {
        assert!(request("begin", json!({"apps":["Safari"]})).is_ok());
        assert!(request("begin", json!({"apps":["/bin/sh"]})).is_err());
        assert_eq!(conversation()["tools"][0]["inputSchema"]["required"], json!(["apps", "send"]));
        let whole = json!({"apps":["Safari"],"task":"Compare both offers in a new note"});
        assert_eq!(request("begin", whole.clone()).unwrap()["task"], whole["task"]);
        assert!(request("begin", json!({"apps":["Safari"],"task":"x".repeat(601)})).is_err());
        assert!(request(
            "begin",
            json!({"apps":["Safari"],"sites":["*.org"],"approved":true})
        )
        .is_err());
        assert!(request("left_click", json!({"frame":1,"coordinate":[10,40]})).is_ok());
        assert!(request("right_click", json!({"frame":1,"coordinate":[10,40]})).is_ok());
        for bad in [
            json!({"coordinate":[1,2]}),
            json!({"frame":0,"coordinate":[1,2]}),
            json!({"frame":1,"coordinate":[-1,2]}),
            json!({"frame":1,"coordinate":[1,2],"pid":55}),
        ] {
            assert!(request("right_click", bad.clone()).is_err());
            assert!(request("left_click", bad).is_err());
        }
        assert!(request("type", json!({"frame":1,"text":"a\0b"})).is_err());
        assert!(request("run", json!({})).is_err());
        assert!(request("window", json!({"frame":513,"number":1})).is_ok());
        assert!(request("window", json!({"frame":12,"number":1})).is_ok());
        assert!(request("window", json!({"frame":12,"number":0})).is_err());
        assert!(request("window", json!({"number":4})).is_err());
        assert!(request("new_window", json!({"frame":12})).is_ok());
        assert_eq!(request("begin", json!({"apps":["Safari"]})).unwrap()["new_window_in"], json!([]));
        let fresh = json!({"apps":["Safari","TextEdit"],"new_window_in":["TextEdit"]});
        assert_eq!(request("begin", fresh).unwrap()["new_window_in"], json!(["TextEdit"]));
        let private = json!({"apps":["Safari"],"private_window_in":["Safari"]});
        assert_eq!(request("begin", private).unwrap()["private_window_in"], json!(["Safari"]));
        assert!(request("begin", json!({"apps":["Safari"],"private_window_in":["/x"]})).is_err());
        assert!(request("new_private_window", json!({"frame":1})).is_ok());
    }

    #[test]
    fn a_job_begins_with_what_the_person_asked_to_be_sent_or_with_nothing() {
        assert_eq!(request("begin", json!({"apps":["Mail"]})).unwrap()["send"], json!([]));
        let one = json!({"to":["Dana Reed <dana@acme.example>","kim@acme.example"],"what":"the plan","words":"send Dana and Kim the plan"});
        for name in ["begin", "sendings"] {
            let with = |send: Value| {
                let mut args = json!({"send":send});
                if name == "begin" {
                    args["apps"] = json!(["Mail"]);
                }
                request(name, args)
            };
            assert_eq!(with(json!([one])).unwrap()["send"], json!([one]));
            assert!(with(json!([])).is_ok());
            // Who gets a copy or a blind copy stands apart from the others.
            for (key, value, fine) in [
                ("cc", json!(["kim@acme.example"]), true),
                ("bcc", json!(["kim@acme.example"]), true),
                ("bcc", json!("kim@acme.example"), false),
                ("bcc", json!([" "]), false),
                ("reply_to", json!(["kim@acme.example"]), false),
            ] {
                let mut copied = one.clone();
                copied[key] = value;
                assert_eq!(with(json!([copied])).is_ok(), fine, "{copied}");
            }
            assert!(with(json!([{"to":[],"bcc":["kim@acme.example"],"what":"a","words":"b"}])).is_ok());
            for bad in [
                json!("Dana"), json!([{"to":[],"what":"a","words":"b"}]), json!([{"to":["Dana"],"what":"a"}]),
                json!([{"to":["Dana"],"what":" ","words":"b"}]), json!([{"to":["Dana"],"what":"a","words":""}]),
                json!([{"to":["Dana"],"what":"a","words":"b","approved":true}]), json!([{"to":"Dana","what":"a","words":"b"}]),
            ] {
                assert!(with(bad.clone()).is_err(), "{bad}");
            }
        }
        assert!(request("resume", json!({"send":[one]})).is_err());
        assert!(request("confirm_click", json!({"frame":3,"kind":"mail","coordinate":[110,210],"effects":[{"target":"Dana","details":"plan"}],"send":[one]})).is_err());
    }

    #[test]
    fn pictures_name_a_frame_and_a_title_never_a_path() {
        let save = |args| request("save_picture", args);
        assert!(save(json!({"frame":3,"title":"Hall façade - north 2"})).is_ok());
        assert!(save(json!({"title":"North"})).is_err());
        assert!(save(json!({"title":"North","frame":0})).is_err());
        assert!(save(json!({"title":"North","frame":1,"path":"other"})).is_err());
        for title in [
            "",
            " ",
            "-",
            "..",
            "/a",
            "a:b",
            "a.png",
            "a\nb",
            &"a".repeat(81),
        ] {
            assert!(save(json!({"title":title,"frame":1})).is_err());
        }
    }

    #[test]
    fn effects_require_an_explanation_and_a_target_but_never_accept_a_grant() {
        let mut args = json!({"frame":3,"kind":"mail","coordinate":[110,210]});
        assert!(request("confirm_click", args.clone()).is_err());
        for bad in [json!([]), json!([""]), json!(["A", "A"]), json!(["A", {}])] {
            args["effects"] = bad;
            assert!(request("confirm_click", args.clone()).is_err());
        }
        let a = json!({"target":"Casey","details":"Send this draft"});
        for b in [
            a.clone(),
            json!({"target":" ","details":"Send"}),
            json!({"target":"Casey"}),
            json!({"target":"Alex","details":"Send","approved":true}),
        ] {
            args["effects"] = json!([a, b]);
            assert!(request("confirm_click", args.clone()).is_err());
        }
        args["effects"] = json!([a,{"target":"Alex","details":"Send this draft"}]);
        assert!(request("confirm_click", args.clone()).is_ok());
        args["approved"] = json!(true);
        assert!(request("confirm_click", args).is_err());
    }
}

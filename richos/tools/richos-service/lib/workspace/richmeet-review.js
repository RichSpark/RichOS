// A calendar location alone is never authority to change a call. The request
// must name the same link, and the host on this Mac must still own it.
async function client(action, input) {
  // Installed service/tools/richos-service/lib/workspace -> engine/scripts.
  const {meeting} = await import('../../../../../scripts/richmeet.mjs');
  return meeting(action, input);
}

export function validCallRequest(r) {
  return ['cancel','edit'].includes(r.action) && r.location === undefined &&
    typeof r.richmeet === 'string' && /^https:\/\/meet\.richos\.ceo\/[^/?#\s]+\/[a-z1-9]{5}-[a-z1-9]{6}$/.test(r.richmeet) &&
    (r.title === undefined || (typeof r.title === 'string' && r.title.trim().length <= 96));
}

// Run on preparation and again inside the provider's fresh event check.
// Never trust a different calendar entry or a previous conversation's link.
export async function withCall(r, proposal, meeting = client) {
  if (r.richmeet === undefined) return proposal;
  const link = r.richmeet;
  if (proposal.before?.location !== link || proposal.event.location !== link) return null;
  const matches = (await meeting('list', {})).meetings.filter(row => row.link === link);
  if (matches.length !== 1) return null;
  const {title, start, end, guests} = matches[0];
  return {...proposal, richmeet:{link,title,start,end,guests}};
}

// Apply a claimed review after revalidation or an authorized call-only update.
// Never use a browser draft or replace pending edits on the host's behalf.
export async function changeCall(r, before, meeting = client, onError) {
  const link = before.link;
  let renamed = false;
  try {
    if (r.action === 'cancel') {
      const result = await meeting('cancel',{link,approved:true});
      return result.canceled === true ? 'done' : 'call-unconfirmed';
    }
    if (r.title && r.title.trim() !== before.title) {
      const change = await meeting('change',{link,title:r.title.trim()});
      if (change.browserDraft || !change.reference) return 'call-conflict';
      const result = await meeting('publish',{reference:change.reference,approved:true});
      if (result.link !== link) return 'call-unconfirmed';
      renamed = true;
    }
    if (r.start) {
      const result = await meeting('move',{link,start:r.start,end:r.end,approved:true});
      if (result.link !== link || Date.parse(result.start) !== Date.parse(r.start) ||
          Date.parse(result.end) !== Date.parse(r.end)) return renamed ? 'rename-only' : 'call-unconfirmed';
    }
    return 'done';
  } catch (error) {
    if (r.action === 'cancel' && error?.code === 'RICHMEET_IN_PROGRESS') return 'call-running';
    onError?.(error,renamed);
    // A lost reply is not proof that a write failed.
    return renamed ? 'rename-only' : 'call-unconfirmed';
  }
}

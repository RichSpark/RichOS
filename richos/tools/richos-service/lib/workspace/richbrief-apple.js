// Read only the snapshot from the signed app. Only the native review handler
// can call EventKit, including when a model tries to submit its own review.
function summary(e) {
  return {id:e.id,etag:e.etag,title:e.title,location:e.location,
    start:new Date(e.start).toISOString(),end:new Date(e.end).toISOString(),
    guests:e.attendees.map(a=>a.email),organizer:e.author.email};
}

export async function appleEvent(r, {selected, snapshot, approve, stillActive, unsupported}) {
  const { account, canEdit } = selected;
  if (snapshot.stage !== 'ready' || !Array.isArray(snapshot.events) ||
      !Number.isSafeInteger(snapshot.fetchedAt) || Math.abs(Date.now()-snapshot.fetchedAt)>10*60_000) {
    return {stage:'unavailable'};
  }
  if (r.action === 'list') {
    const start = Date.parse(r.start), end = Date.parse(r.end);
    if (start < snapshot.fetchedAt-31*86400000 || end > snapshot.fetchedAt+90*86400000) return {stage:'outside-window'};
    const events = snapshot.events.filter(e => e.start < end && e.end > start).sort((a,b)=>a.start-b.start);
    return {stage:'ready',account,canInvite:false,events:events.slice(0,100).map(e=>({...summary(e),editable:e.editable,allDay:e.isAllDay})),
      more:events.length>100,asOf:new Date(snapshot.fetchedAt).toISOString()};
  }
  if (!canEdit || !snapshot.writable || !snapshot.target) return {stage:'read-only'};

  let before;
  if (r.action !== 'create') {
    const rows = snapshot.events.filter(e=>e.id === r.id);
    if (rows.length !== 1 || rows[0].etag !== r.etag) return {stage:'changed'};
    if (rows[0].attendees.length) return unsupported('apple-guests');
    if (!rows[0].onTarget || !rows[0].editable) return {stage:'unsupported'};
    before = summary(rows[0]);
  }
  const event = {...before,title:r.title?.trim() ?? before?.title,location:r.location?.trim() ?? before?.location ?? '',
    start:r.start ? new Date(r.start).toISOString() : before?.start,
    end:r.end ? new Date(r.end).toISOString() : before?.end,guests:[]};
  const proposal = {vendor:'apple',account,action:r.action,before,event,guests:[]};
  // Only a separate, explicit invitation handoff may accompany a local
  // creation. The EventKit mutation itself must contain no guests.
  if (r.action === 'create' && r.guests?.length) proposal.inviteInCalendar = r.guests;
  if (!stillActive()) return {stage:'inactive'};
  if (approve) await approve(proposal,selected);
  return {stage:'declined'};
}

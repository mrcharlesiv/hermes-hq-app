import { frame } from './mixed-queue'

// Core appends path hints after the notice footer and stamps that WHOLE text.
export function mixedPictures(paths = ['/srv/demo/one.png','/srv/demo/two.png'], caption = 'The dots stay.', id = 71) {
  const text = frame([caption])+'\n\n'+paths.map(path=>'[Image attached at: '+path+']').join('\n')
  const content = [{type:'text',text},...paths.map(() => ({type:'image_url',image_url:{url:'data:image/png;base64,abcd'}}))]
  return {row_kind:'message' as const,role:'user' as const,row_id:id,text:content,content,
    display_metadata:{submission_id:'demo-'+id,submission_ids:['demo-'+id],typed_ask:text}}
}

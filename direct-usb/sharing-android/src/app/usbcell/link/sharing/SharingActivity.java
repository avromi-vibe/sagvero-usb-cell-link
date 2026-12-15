package app.usbcell.link.sharing;

import android.Manifest;
import android.app.*;
import android.content.*;
import android.content.pm.PackageManager;
import android.graphics.Color;
import android.graphics.Typeface;
import android.graphics.drawable.*;
import android.os.*;
import android.view.*;
import android.widget.*;

public final class SharingActivity extends Activity {
    private static final int NAVY=Color.rgb(11,18,24),CARD=Color.rgb(20,30,39),ACCENT=Color.rgb(230,195,154),GOLD=ACCENT;
    private static final int WHITE=Color.rgb(245,241,234),MUTED=Color.rgb(175,170,162);
    private TextView status,stateLabel;
    private final Handler handler=new Handler(Looper.getMainLooper());
    private final Runnable refresh=new Runnable() {
        public void run() {
            String message=SharingService.status;status.setText(message);
            boolean stopped=message.equals("Stopped"),failed=message.startsWith("Could not")||message.startsWith("USB listener stopped");
            stateLabel.setText(failed?"NEEDS ATTENTION":stopped?"READY WHEN YOU ARE":"SHARING SERVICE");
            stateLabel.setTextColor(failed?GOLD:stopped?MUTED:ACCENT);
            handler.postDelayed(this,1000);
        }
    };
    @Override public void onCreate(Bundle state) {
        super.onCreate(state);getWindow().setStatusBarColor(NAVY);getWindow().setNavigationBarColor(NAVY);
        LinearLayout page=new LinearLayout(this);page.setOrientation(LinearLayout.VERTICAL);page.setPadding(dp(24),dp(28),dp(24),dp(28));
        ScrollView scroll=new ScrollView(this);scroll.setFillViewport(true);scroll.setBackgroundColor(NAVY);scroll.addView(page);
        scroll.setOnApplyWindowInsetsListener((view,insets)->{
            page.setPadding(dp(24),dp(24)+insets.getSystemWindowInsetTop(),dp(24),dp(24)+insets.getSystemWindowInsetBottom());return insets;
        });
        ImageView brand=new ImageView(this);brand.setImageResource(getResources().getIdentifier("sagvero_wordmark","drawable",getPackageName()));brand.setScaleType(ImageView.ScaleType.FIT_CENTER);brand.setContentDescription("Sagvero");page.addView(brand,new LinearLayout.LayoutParams(-1,dp(132)));
        TextView title=text("USB Cell Link",32,WHITE);title.setTypeface(Typeface.create("serif",Typeface.NORMAL));title.setGravity(Gravity.CENTER);title.setPadding(0,dp(16),0,dp(5));page.addView(title);
        TextView subtitle=text("Your phone. Your connection.",14,MUTED);subtitle.setGravity(Gravity.CENTER);page.addView(subtitle);
        TextView intro=text("Mobile data for your Windows PC,\nconnected by USB.",17,WHITE);intro.setGravity(Gravity.CENTER);intro.setPadding(0,dp(18),0,0);intro.setLineSpacing(dp(3),1);page.addView(intro);
        LinearLayout statusCard=card();statusCard.setPadding(dp(20),dp(20),dp(20),dp(22));
        stateLabel=text("READY WHEN YOU ARE",11,MUTED);stateLabel.setLetterSpacing(.08f);stateLabel.setTypeface(Typeface.DEFAULT,Typeface.BOLD);statusCard.addView(stateLabel);
        status=text(SharingService.status,20,WHITE);status.setPadding(0,dp(10),0,0);status.setLineSpacing(dp(3),1);statusCard.addView(status);
        LinearLayout.LayoutParams statusParams=new LinearLayout.LayoutParams(-1,-2);statusParams.topMargin=dp(28);statusParams.bottomMargin=dp(18);page.addView(statusCard,statusParams);
        LinearLayout buttons=new LinearLayout(this);buttons.setOrientation(LinearLayout.HORIZONTAL);
        Button start=button("Start sharing",true);Button stop=button("Stop sharing",false);
        LinearLayout.LayoutParams first=new LinearLayout.LayoutParams(0,dp(56),1);first.rightMargin=dp(6);
        LinearLayout.LayoutParams second=new LinearLayout.LayoutParams(0,dp(56),1);second.leftMargin=dp(6);
        buttons.addView(start,first);buttons.addView(stop,second);page.addView(buttons);
        start.setOnClickListener(v->startSharing());stop.setOnClickListener(v->stopService(new Intent(this,SharingService.class)));
        LinearLayout steps=card();steps.setPadding(dp(20),dp(20),dp(20),dp(20));
        TextView setup=text("GET CONNECTED",11,GOLD);setup.setLetterSpacing(.08f);setup.setTypeface(Typeface.DEFAULT,Typeface.BOLD);steps.addView(setup);
        addStep(steps,"1","Turn on mobile data and USB debugging.");
        addStep(steps,"2","Plug your phone into your Windows PC.");
        addStep(steps,"3","Start sharing here, then connect in the Windows app. Accept the phone’s authorization prompt.");
        LinearLayout.LayoutParams stepsParams=new LinearLayout.LayoutParams(-1,-2);stepsParams.topMargin=dp(24);page.addView(steps,stepsParams);
        TextView note=text("Keep Android’s USB tethering switch off. The Windows app connects directly; adb.exe is not required.",13,MUTED);note.setLineSpacing(dp(3),1);note.setPadding(0,dp(18),0,0);page.addView(note);
        TextView promise=text("No app trial • No app data quota • No app speed cap",12,ACCENT);promise.setPadding(0,dp(22),0,0);promise.setLineSpacing(dp(3),1);page.addView(promise);
        TextView details=text("Actual speed and data classification depend on your mobile plan and connection.",12,MUTED);details.setPadding(0,dp(8),0,0);page.addView(details);
        TextView credit=text("Created by Sagvero",13,WHITE);credit.setPadding(0,dp(28),0,0);page.addView(credit);
        TextView version=text("USB Cell Link  •  Version 0.6.0",11,MUTED);version.setPadding(0,dp(5),0,0);page.addView(version);
        setContentView(scroll);
    }
    private void addStep(LinearLayout layout,String number,String label) {
        LinearLayout row=new LinearLayout(this);row.setPadding(0,dp(16),0,0);
        TextView numeral=text(number,15,ACCENT);numeral.setTypeface(Typeface.DEFAULT,Typeface.BOLD);row.addView(numeral,new LinearLayout.LayoutParams(dp(28),-2));
        TextView body=text(label,15,WHITE);body.setLineSpacing(dp(2),1);row.addView(body,new LinearLayout.LayoutParams(0,-2,1));layout.addView(row);
    }
    private LinearLayout card() {LinearLayout layout=new LinearLayout(this);layout.setOrientation(LinearLayout.VERTICAL);layout.setBackground(shape(CARD,0));return layout;}
    private TextView text(String value,float size,int color) {TextView view=new TextView(this);view.setText(value);view.setTextSize(size);view.setTextColor(color);view.setFontFeatureSettings("kern");return view;}
    private GradientDrawable shape(int fill,int stroke) {GradientDrawable shape=new GradientDrawable();shape.setColor(fill);shape.setCornerRadius(dp(10));if(stroke!=0)shape.setStroke(dp(1),stroke);return shape;}
    private Button button(String label,boolean primary) {
        Button button=new Button(this);button.setText(label);button.setAllCaps(false);button.setTextSize(15);button.setTypeface(Typeface.DEFAULT,Typeface.BOLD);button.setTextColor(primary?NAVY:WHITE);
        StateListDrawable background=new StateListDrawable();background.addState(new int[]{android.R.attr.state_pressed},shape(primary?Color.rgb(211,176,135):Color.rgb(36,43,48),primary?0:ACCENT));background.addState(new int[]{},shape(primary?ACCENT:CARD,primary?0:Color.rgb(85,70,56)));button.setBackground(background);return button;
    }
    private int dp(float value) {return Math.round(value*getResources().getDisplayMetrics().density);}
    private void startSharing() {
        if(Build.VERSION.SDK_INT>=33&&checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS)!=PackageManager.PERMISSION_GRANTED)
            requestPermissions(new String[]{Manifest.permission.POST_NOTIFICATIONS},1);
        startForegroundService(new Intent(this,SharingService.class));
    }
    @Override protected void onResume() {super.onResume();handler.post(refresh);}
    @Override protected void onPause() {handler.removeCallbacks(refresh);super.onPause();}
}
